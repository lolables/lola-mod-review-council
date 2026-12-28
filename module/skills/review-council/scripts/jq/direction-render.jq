# Text of a direction brief. Library, shared by rc-render-direction.sh and the
# batch driver's digest. Everything in a brief is model text shaped by a diff
# its author controls, so each field is cleaned where it is printed.
#
# The markdown escapers arrive as filter arguments: jq 1.8.2 aborts when one
# module calls into another.

# One line with no control, zero-width or bidirectional characters.
def term_line:
  gsub("[\\x{00}-\\x{1f}\\x{7f}-\\x{9f}\\x{2028}\\x{2029}]"; " ")
  | gsub("[\\x{ad}\\x{34f}\\x{61c}\\x{180e}\\x{200b}-\\x{200f}\\x{202a}-\\x{202e}\\x{2060}-\\x{206f}\\x{feff}\\x{e0000}-\\x{e007f}]"; "");

# Text from the change or an issue is named as such, so it cannot pass for the
# project's own position.
def _place: if .type == "issue" then "linked issue" else .path // "change description" end;
def _origin: if .type == "change" and .path then " (this change)" else "" end;
def _cite: "\(_place | term_line)\(_origin): \"\(.quote | term_line)\"";
# Three ways to have no purpose to show, and only one of them is the project's.
def _no_purpose:
  if .purpose_status == "unverified" then "stated, but its quote could not be found"
  elif .purpose_status == "unread" then "not checked"
  else "no documented purpose found" end;
def _unread: "The project could not be checked out: only the change itself was read.";
def _items($n): "\($n) item\(if $n == 1 then "" else "s" end)";
# A point whose quote was not found is not shown, but it was raised: saying
# there was nothing would be false. Records from an older council lack the count.
def _nothing:
  if (.dropped_points // 0) > 0 then "Points were raised, but none could be checked against its source."
  else "Nothing to raise about the idea itself." end;
def _grounded: [.questions[] | select(.source != null)];
def _curious: [.questions[] | select(.source == null)];

# The body lines after the heading, shared by a single run and the digest.
def direction_body:
  if .assessment == "incomplete" or .assessment == "not_applicable" then
    "Reason:   \(.reason // "unknown" | term_line)"
  else
    (if .purpose then "Purpose:  \(.purpose.statement | term_line)", "          \(.purpose.source | _cite)"
     else "Purpose:  \(_no_purpose)" end),
    (if .project_read == false then "Note:     \(_unread)" else empty end),
    "For:      \(.case_for | term_line)",
    (.concerns[] | "Concern:  \(.text | term_line)", "          \(.source | _cite)"),
    (_grounded[] | "Ask:      \(.text | term_line)", "          \(.source | _cite)"),
    (if .assessment == "fits" then _nothing else empty end),
    (if .dropped_quotes > 0 then "\(_items(.dropped_quotes)) dropped: quote not found." else empty end),
    (_curious[] | "Just curious (nothing in the project prompted this): \(.text | term_line)")
  end;

def direction_terminal:
  "DIRECTION: \(.assessment | gsub("_"; " "))", direction_body;

def direction_report(md; code):
  def text: term_line | md;
  def cite: "\(_place | term_line | code)\(_origin): \"\(.quote | text)\"";
  "## Direction", "",
  "_Private to whoever ran this review. It does not affect the verdict._", "",
  "**\(.assessment | gsub("_"; " "))**", "",
  if .assessment == "incomplete" or .assessment == "not_applicable" then "- Reason: \(.reason // "unknown" | text)"
  else
    (if .purpose then "- Purpose: \(.purpose.statement | text) (\(.purpose.source | cite))"
     else "- Purpose: \(_no_purpose)" end),
    (if .project_read == false then "- Note: \(_unread)" else empty end),
    "- For: \(.case_for | text)",
    (.concerns[] | "- Concern: \(.text | text) (\(.source | cite))"),
    (_grounded[] | "- Ask: \(.text | text) (\(.source | cite))"),
    (if .assessment == "fits" then "- " + _nothing else empty end),
    (if .dropped_quotes > 0 then "- \(_items(.dropped_quotes)) dropped: quote not found." else empty end),
    (_curious[] | "- Just curious (nothing in the project prompted this): \(.text | text)")
  end, "";

# One batch row from a slurped record file. Anything but exactly one brief of
# the expected shape is incomplete: the file came out of a session that read an
# untrusted change.
def direction_row($pr; $url):
  def cited: type == "object" and (.quote | type) == "string" and (.path | . == null or type == "string");
  def item: type == "object" and (.text | type) == "string";
  def usable:
    type == "object"
    and (.assessment | IN("fits", "worth_a_look", "incomplete", "not_applicable"))
    and (.title | type) == "string" and (.case_for | type) == "string"
    and (.reason | . == null or type == "string") and (.purpose_status | . == null or type == "string")
    and (.project_read | . == null or type == "boolean")
    and (.would_hold | . == null or type == "boolean") and (.dropped_quotes | type) == "number"
    and (.purpose | . == null or ((.statement | type) == "string" and (.source | cited)))
    and (.concerns | type) == "array" and all(.concerns[]; item and (.source | cited))
    and (.questions | type) == "array" and all(.questions[]; item and (.source | . == null or cited));
  (if length == 1 and (.[0] | try usable catch false) then .[0]
   else {assessment: "incomplete", reason: "no usable brief was recorded", title: "", would_hold: false, dropped_quotes: 0} end)
  + {pr: $pr, url: $url};

# The end-of-batch digest, from an array of rows. PRs that fit are a count.
def direction_digest:
  def head: "  \(.pr)" + (if .title != "" then "  \(.title | term_line)" else "" end) + "  \(.url)"
    + (if .would_hold then "   [would have been put on hold]" else "" end);
  def group($title; f): map(select(f)) | if length > 0 then "", $title, .[] else empty end;
  def n($a): map(select(.assessment == $a)) | length;
  "DIRECTION: \(length) reviewed, \(n("worth_a_look")) worth a look, \(n("fits")) fit, \(n("incomplete")) incomplete"
    + (n("not_applicable") | if . > 0 then ", \(.) not applicable" else "" end),
  (group("WORTH A LOOK"; .assessment == "worth_a_look")
    | if type == "object" then head, (direction_body | "        " + .) else . end),
  (group("QUOTES DROPPED"; .assessment == "fits" and .dropped_quotes > 0)
    | if type == "object" then head + "   " + _items(.dropped_quotes) else . end),
  (group("INCOMPLETE"; .assessment == "incomplete")
    | if type == "object" then head + "   " + (.reason // "unknown" | term_line) else . end);
