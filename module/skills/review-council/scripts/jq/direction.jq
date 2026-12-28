# The direction brief's reply check and brief builder. Library: callers load it
# with `jq -L "$RC_JQ_DIR" 'include "direction"; ...'`.

def _line: type == "string" and test("[^[:space:]]");
def _keys($allowed): (keys - $allowed) == [];

# Why <source> is malformed, or empty. $kinds is the list of types it may have.
def _source_fault($types):
  if type != "object" then "a source must be an object"
  elif _keys(["type", "path", "quote"]) | not then "a source has an unknown field"
  elif (.type | IN($types[])) | not then "a source here must have type \($types | join(" or "))"
  elif (.quote | _line) | not then "a source needs a quote"
  elif .quote | test("[\n\r]") then "a quote must be a single line"
  elif has("path") and (.path | _line | not) then "a source path must be a non-empty string"
  elif has("path") and (.path | test("[[:cntrl:]]")) then "a source path must not hold control characters"
  elif .type == "issue" and has("path") then "an issue source takes no path"
  elif .type == "project" and (has("path") | not) then "a project source needs a path"
  else empty end;

# The first fault in a reply, or empty when it is usable.
def direction_fault($receipt):
  def concern_types: if .kind == "ownership_cost" then ["project", "change"] else ["project"] end;
  first(
    if type != "object" then "the reply is not a JSON object" else
      (if _keys(["agent", "receipt", "purpose", "case_for", "concerns", "questions"]) | not then "the reply has an unknown field" else empty end),
      (if .receipt != $receipt then "the receipt does not match" else empty end),
      (if .case_for | _line | not then "case_for is missing" else empty end),
      (if (.concerns | type) != "array" or (.questions | type) != "array" then "concerns and questions must be arrays"
       elif (.concerns | length) > 20 or (.questions | length) > 20 then "too many concerns or questions" else
        (.concerns[]
          | if type != "object" then "a concern must be an object"
            elif _keys(["kind", "text", "source"]) | not then "a concern has an unknown field"
            elif .kind | IN("duplicate", "non_goal", "ownership_cost", "placement") | not then "a concern has an unknown kind"
            elif .text | _line | not then "a concern needs text"
            else concern_types as $t | .source | _source_fault($t) end),
        (.questions[]
          | if type != "object" then "a question must be an object"
            elif _keys(["text", "source"]) | not then "a question has an unknown field"
            elif has("source") | not then "a question needs a source, or null"
            elif .text | _line | not then "a question needs text"
            elif .text | contains("?") | not then "a question must ask something: its text has no question mark"
            elif .source == null then empty
            else .source | _source_fault(["project", "change", "issue"]) end)
      end),
      (if .purpose == null then empty
       elif (.purpose | type) != "object" or (.purpose.statement | _line | not) then "purpose needs a statement, or null"
       else .purpose.source | _source_fault(["project"]) end)
    end);

def _clip($n): if length > $n then .[:$n - 3] + "..." else . end;

# Every quote to check, one object per line: where it sits and what it cites.
def direction_quotes:
  (select(.purpose != null) | {slot: "purpose", i: 0} + .purpose.source),
  (.concerns | to_entries[] | {slot: "concerns", i: .key} + .value.source),
  (.questions | to_entries[] | select(.value.source != null) | {slot: "questions", i: .key} + .value.source);

# The brief, from a valid reply and $found: the {slot, i} of each quote that
# was found. The assessment is decided here and never read from the reply. When
# the project could not be read ($project_read false), silence means nothing: an
# agent that saw only the diff cannot know of a non-goal or a duplicate. When no
# base commit was found ($base_known false), project text the diff does not show
# cannot be dated, so losing such a quote does not make a fit either. A quote from
# the change or an issue never needed one: not found is not found.
def direction_brief($found; $project_read; $base_known):
  def ok($slot; $i): any($found[]; .slot == $slot and .i == $i);
  def cite: if . == null then null else {type, path: (if .path then .path | _clip(300) else null end), quote: (.quote | _clip(200))} end;
  . as $r
  | [$r.concerns | to_entries[] | select(ok("concerns"; .key)) | .value
      | {kind, text: (.text | _clip(400)), source: (.source | cite)}] as $concerns
  | [$r.questions | to_entries[] | select(.value.source != null and ok("questions"; .key)) | .value
      | {text: (.text | _clip(300)), source: (.source | cite)}] as $asked
  | [$r.questions[] | select(.source == null) | {text: (.text | _clip(300)), source: null}] as $curious
  | $asked[:3] as $asked_kept
  | $curious[:([1, 3 - ($asked_kept | length)] | min)] as $curious_kept
  | ($r.purpose != null and ok("purpose"; 0)) as $purpose_ok
  | [direction_quotes | select(.slot != "purpose") | select(ok(.slot; .i) | not)] as $lost
  | (if ($concerns | length) + ($asked_kept | length) > 0 then null
      elif $project_read | not then "the project could not be checked out, so its purpose, non-goals and features were not read"
      elif any($lost[]; .type == "project") and ($base_known | not) then "points were raised, but with no base commit their quotes could not be checked: fetch the base branch, then review again"
      else null end) as $gap
  | {
      assessment: (if ($concerns | length) + ($asked_kept | length) > 0 then "worth_a_look"
        elif $gap then "incomplete" else "fits" end),
      reason: $gap,
      project_read: $project_read,
      purpose_status: (if $purpose_ok then "found" elif $r.purpose != null then "unverified"
        elif $project_read then "none" else "unread" end),
      purpose: (if $purpose_ok then {statement: ($r.purpose.statement | _clip(300)), source: ($r.purpose.source | cite)} else null end),
      case_for: ($r.case_for | _clip(500)),
      concerns: $concerns[:5],
      questions: ($asked_kept + $curious_kept),
      dropped_points: ($lost | length),
      dropped_quotes: (([direction_quotes] | length) - ($found | length)),
      dropped_limit: (($concerns | length) - ($concerns[:5] | length)
        + ($asked | length) - ($asked_kept | length) + ($curious | length) - ($curious_kept | length)),
      would_hold: any($concerns[]; .kind == "duplicate" or .kind == "non_goal")
    };
