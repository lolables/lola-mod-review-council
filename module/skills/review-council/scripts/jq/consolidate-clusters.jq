# Apply a cross-agent consolidation manifest to a findings document.
#
# Input:  findings.json (the whole document).
# Args:   --argjson clusters '[{"members":[{id,file,line,agent}, ...]}, ...]'
# Output: the same document with each cluster's members merged into one
#         surviving primary.
#
# For each cluster the most severe member becomes the primary; the rest are
# folded into primary.provenance.consolidated_from and removed, along with any
# credits they were carrying: a reviewer credited only on a folded finding would
# otherwise hold nothing, and rc-recompute-verdicts.sh would publish its REQUEST
# CHANGES as APPROVE (RC-355).
#
# A member's id names one finding. Without one, file, line and agent match every
# finding that agent filed at the line, distinct defects included (RC-356). An id
# must agree with the file and agent beside it, so a mistyped one folds nothing.
#
# A cluster resolving to fewer than two DISTINCT findings is a no-op — a manifest
# can cite a member that verification stripped, or name one member twice, and
# rewriting a lone finding as its own merge would be a lie about what happened.
#
# A script finding (provenance.validator.result == "SCRIPT") is never touched:
# it cannot be a member, a primary, or removed. The manifest is model-written,
# and folding the finding into a reviewer's would leave it where validation can
# retract it. The rule sits in the reducer rather than in a filter over the
# manifest because the reducer iterates whatever shape it is handed — objects
# as well as arrays — and a filter has to anticipate every one of them.
#
# duplicates_consolidated and consolidation_records accumulate across clusters
# rather than being replaced, so an exact-dedup count already in the document
# survives.

def rank: {"CRITICAL": 5, "HIGH": 4, "MEDIUM": 3, "LOW": 2, "INFO": 1}[.] // 0;
# impact is optional (required only on HIGH/CRITICAL), so an absent one adds no
# key rather than a null the renderer would have to special-case.
def credit: {agent, severity, angle: .description, recommendation}
	+ (if .impact != null then {impact} else {} end);
def ident: {file: .file, line: .line, agent: .agent};
def names($f): .file == $f.file and .agent == $f.agent
	and (if .id != null then .id == $f.id else .line == $f.line end);
def script: .provenance.validator.result == "SCRIPT";

. as $root
| (reduce $clusters[] as $c (
	{verified: ($root.verified // []), records: [], semantic: 0};
	( [ $c.members[] as $m | .verified[] | . as $f
	    | select((script | not) and ($m | names($f))) ] ) as $found
	# With ids in the manifest a finding is identified by its own, so two
	# findings by one agent at one line are told apart below.
	| ( any($c.members[]; .id != null) ) as $by_id
	| def key: ident + (if $by_id then {id} else {} end);
	  .
	# Distinct identities, not raw matches. A manifest can name one member
	# twice, and one agent can file two findings at the same line; either way
	# `$found` holds two entries the reducer has nothing to fold between. The
	# old `($found | length) < 2` let that through, appended a record claiming a
	# merge that never happened, and — because nothing was removed — never
	# engaged on the next pass, so the record was appended again on every run of
	# the iteration loop.
	| ( $found | map(key) | unique ) as $idents
	| if ($idents | length) < 2 then .
	  else
	    ( $found | to_entries ) as $entries
	    # Secondaries are selected by POSITION, not by identity. Two findings in
	    # one cluster can share {file,line,agent} — one agent filing two claims
	    # at the same line — and an identity filter drops such a sibling from
	    # $secs while the rewrite below still matches it. It was folded nowhere
	    # and emitted as a second copy of the primary: the count looked right
	    # while the reviewer's actual claim vanished.
	    | ( $entries | sort_by([ (.value.severity | rank), (.value.evidence | length), .value.agent ]) | last ) as $pentry
	    | $pentry.value as $primary
	    | ( $entries | map(select(.key != $pentry.key)) | map(.value) ) as $secs
	    | ( [ $secs[] | credit, (.provenance.consolidated_from // [])[] ] ) as $folded
	    | ( if ($found | any(.verdict == "REQUEST CHANGES"))
	        then "REQUEST CHANGES" else $primary.verdict end ) as $verdict
	    | ( $primary + {verdict: $verdict}
	        + {provenance: (($primary.provenance // {})
	            + {consolidated_from: (($primary.provenance.consolidated_from // []) + $folded)})} ) as $newprimary
	    | ( [ $secs[] | key ] ) as $secids
	    # Emit the primary on its FIRST identity match and drop every later one.
	    # A plain map would rewrite every finding sharing the primary's identity
	    # into $newprimary, duplicating it. Accumulating into an array is what
	    # makes "have I emitted it yet?" answerable at all — `map` has no memory
	    # of the elements it already produced.
	    #
	    # `any(f)` rebinds `.` to each element of ITS input, so a bare `key`
	    # inside would be evaluated against the $secids element rather than the
	    # finding being filtered — reducing the test to `secid == secid`, always
	    # true, which deletes every non-primary finding in the array. Capture
	    # the finding as $fid at the boundary.
	    #
	    # A script finding is never in $found, but a reviewer finding can share
	    # its identity, so it is let through before any identity test and left
	    # out of the "emitted yet?" one: matching there, it would stand in for
	    # the primary and the primary would never be written.
	    | .verified = ( reduce .verified[] as $f ([];
	        ($f | key) as $fid
	        | if ($f | script) then . + [$f]
	          elif $fid == ($primary | key)
	          then (if (map(select(script | not) | key) | any(. == $fid)) then . else . + [$newprimary] end)
	          elif ($secids | any(. == $fid)) then .
	          else . + [$f] end ) )
	    | .records += [ {primary: ($primary | ident), merged: ($secs | map(ident))} ]
	    | .semantic += ($secs | length)
	  end
)) as $acc
| $root
	+ {verified: $acc.verified}
	+ {duplicates_consolidated: (($root.duplicates_consolidated // 0) + $acc.semantic)}
	+ {consolidation_records: (($root.consolidation_records // []) + $acc.records)}
