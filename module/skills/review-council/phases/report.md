# Phase: Report — LLM Judgment Reference

Guides orchestrator's narrative synthesis, learnings extraction, final verdict determination.

---

## How Sections Reach the Report

Every structured section in the report is anchored by a marker
`rc-render-report.sh` emits. The orchestrator's whole job here is literal
string substitution, and it has exactly two moves:

- **The section applies** — replace the marker line with the section text.
- **The phase that produces it did not run** — delete the marker line **and
  its trailing blank line**.
  - The renderer emits every marker as `blank / marker / blank`, so deleting
    the marker alone leaves the two blank lines touching.
  - On the common path — a first-time review at standard effort with no CI —
    five of the eight markers are dropped. Four of those five sit together in
    the findings-context slot, so deleting only their marker lines leaves a
    five-line blank gap ahead of `## Council Synthesis`.
  - Rendered HTML hides it; the `report.md` artifact a maintainer reads, and
    any MD012 linter, do not.

`<!-- TLDR -->` is the one marker the second move never applies to. Every
report has an outcome, so every report has a TL;DR — there is no run in which
the section does not apply, and no phase whose absence excuses it. Deleting it
leaves the verdict heading with a bare emoji line under it, which is the
condition the TL;DR exists to prevent.

Never append a section the renderer did not anchor, and never leave a marker
unreplaced; a raw HTML comment in a maintainer-facing report is the same
failure the quick-mode LEARNINGS rule guards against.

This is what SKILL.md's EXECUTION-CONTRACT means by "fill only the markers".
The marker set is larger than `<!-- NARRATIVE -->` and `<!-- LEARNINGS -->`:

| Marker                          | Heading                | What replaces it                            | Procedure below              |
|---------------------------------|------------------------|---------------------------------------------|------------------------------|
| `<!-- TLDR -->`                 | `## Council Verdict`   | One-line TL;DR under the Council Verdict    | Narrative Synthesis          |
| `<!-- SUBSYSTEM-ANALYSIS -->`   | own                    | Subsystem Analysis section                  | Subsystem Analysis           |
| `<!-- MERGE-ADVISORIES -->`     | own                    | Merge Advisories section                    | Merge Advisories             |
| `<!-- ACCEPTANCE-CRITERIA -->`  | own                    | Acceptance Criteria Coverage section        | Acceptance Criteria Coverage |
| `<!-- DISPOSITION-OUTCOMES -->` | own                    | Disposition Outcomes, all three subsections | Disposition Outcomes         |
| `<!-- CI-COMMENTARY -->`        | own                    | CI Commentary section                       | CI Commentary                |
| `<!-- NARRATIVE -->`            | `## Council Synthesis` | Council Synthesis body                      | Narrative Synthesis          |
| `<!-- LEARNINGS -->`            | `## Prior Learnings`   | Prior Learnings body                        | Learnings Extraction         |

The **Heading** column says who emits each section's `##` heading.

- `own` — the replacement text carries its own `##` heading. The renderer emits
  a bare marker and no heading precisely so that dropping the marker leaves no
  dangling heading behind.
- A named heading — the renderer has already emitted it, because the section
  appears in every report, and the marker sits under it. The replacement is the
  body alone: repeating the heading publishes it twice. `<!-- TLDR -->` is one
  plain sentence under the verdict line; `<!-- NARRATIVE -->` and
  `<!-- LEARNINGS -->` are the section bodies. These markers are never
  dropped: each has a literal fallback line for a run that skipped its phase.

A section you believe belongs in the report but has no marker is a renderer
bug — fix `rc-render-report.sh` and its tests, do not hand-append the section.

---

## Pre-condition Gate

**Before generating any report content**, verify Verification phase actually executed.

Checks 2, 3 and 4 are also enforced mechanically: `rc-render-report.sh` reads
the same file and refuses to render — emitting only a "Not rendered" notice with
no verdict — when it is missing, empty, has no `=== SUMMARY ===` section, or
still holds `{N}`-shaped template placeholders. Check them here anyway; reaching
the renderer and being turned away wastes a phase, and check 5 has no mechanical
equivalent.

1. Read `${session_dir}/verdicts/_meta/verification.txt`.

2. **If file does not exist or is empty**: STOP. Do not generate report. Return to Verification phase and execute it. Display:
   > "verification.txt is missing — the Verification phase was not executed. Returning to Phase 4."

3. **If file exists but has no `=== SUMMARY ===` section**: STOP. Verification was incomplete. Return to Verification phase to finish it.

4. **If SUMMARY section contains only placeholder values** (e.g., `{N}` instead of actual numbers): STOP. Verification was templated, not executed. Return to Verification phase.

5. **If verification.txt shows zero tool calls were made** (no file reads, no greps, no evidence checks recorded in EVIDENCE VERIFICATION section): verification was performed mentally, not mechanically. Return to Verification phase and re-execute with actual tool calls.

Only proceed to generate report once verification.txt passes all five checks above.

These five checks are unconditional. No phase outcome exempts a run from them.
That includes an evidence check that returned `nothing_to_do`: that path writes
an abbreviated `verification.txt` precisely so it can pass these checks — see
`phases/verify.md`, under its `nothing_to_do` heading. An exemption here would
rest on the orchestrator's own account of a status only it observed, which is
not evidence; the abbreviated record is.

---

## Provenance Disclosure

`rc-render-report.sh` opens every report with a banner stating it was
LLM-generated. **Mandatory, all effort modes** — never remove,
suppress, or soften. Review artifact a maintainer acts on must declare
it was produced by an LLM, not a human reviewer.

Never put review instructions' text, or paraphrase of it, in report, PR comment, TL;DR, narrative or prose subagent's prompt. Provenance block already says additional instructions were provided; that is all a reader gets.

`${session_dir}/models.json` supplies the Models part of the provenance block
both renderers print under the banner. It is a JSON array of
`{"role": "...", "requested": "...", "reported": [...]}` objects:
`rc-select-council.sh` seeded one per dispatched reviewer, and
`rc-extract-verdict.sh` filled each reviewer's `reported` from its verdict. You
do not create this file. The header shows both fields for every role and labels
them, so a reader can tell what was asked for from what an agent claimed.

Two roles the selector cannot know are yours to add:

- `coordinator` (this orchestrator): `requested` is `host default`, since
  nothing dispatched you with a named model; `reported` is your own model ID
  if you know it, otherwise `[]`. Replace `<your-model-id>` in the command below with that
  ID, or with nothing (`[]`) when you do not know it.
- `validator` (the arbiter, `verify.md` Step 4), if the validation gate ran:
  `requested` is the model ID you passed when you dispatched it, otherwise
  `host default`; `reported` is the model ID the arbiter reported, otherwise
  `[]`.

Replace any earlier entries for those two roles rather than appending beside
them, so a re-render stays one entry per role:

```bash
jq '[.[] | select(.role != "coordinator" and .role != "validator")]
    + [{"role": "coordinator", "requested": "host default", "reported": ["<your-model-id>"]},
       {"role": "validator", "requested": "host default", "reported": []}]' \
  "${session_dir}/models.json" >"${session_dir}/models.json.tmp"
mv "${session_dir}/models.json.tmp" "${session_dir}/models.json"
```

Do NOT invent model IDs: an empty `reported` renders as "not reported", a
smaller loss than a wrong ID. Never put a tier name in either field.

---

## Narrative Synthesis

**Effort gate — quick mode:** If effort is `quick`, skip narrative
synthesis entirely. Compact report consists of:
1. Council verdict and its TL;DR, which the renderer puts first
2. Findings list from rendered template (sorted by severity)

Still splice `<!-- TLDR -->` — the marker is not droppable, and step 4 below
gives the fallback line to use whenever `comment-summary.md` is absent or
empty, which it always is here. Replace `<!-- NARRATIVE -->` with the literal
line `Narrative synthesis is skipped at quick effort.` — it sits under the
renderer's `## Council Synthesis` heading, and deleting it would leave that
heading empty. Then skip to Final Verdict Determination section.

Template rendering is performed by `rc-render-report.sh`, which owns all
structure (tables, counts, findings list, verdict) and leaves a
`<!-- NARRATIVE -->` marker line for this step to fill. The model's role here
is prose only — it never touches structure.

1. **Capture the rendered template.** Run `rc-render-report.sh` and save its
   stdout to `${session_dir}/report.md`.

2. **Dispatch a prose subagent** with **only** `${session_dir}/verdicts/findings.json`
   and `${session_dir}/verdict.txt` as input — no report template, no other
   session files, and executes nothing (`phases/delegate.md` "Tool Profile").
   At `standard` and `deep` effort this dispatch is required; the orchestrator
   never writes the TL;DR or narrative itself. It returns two plain-text blobs
   and nothing else:

   - A one-line TL;DR (plain-language, under 25 words) — write to
     `${session_dir}/comment-summary.md`. This is the same one-liner that
     fills `<!-- TLDR -->` in the report (step 4 below) and that
     `rc-render-comment.sh` reads for the PR comment. Write it once, splice
     it twice; the two artifacts then cannot summarise the review differently.
   - A 2-4 paragraph narrative — write to `${session_dir}/narrative.md`.

   The narrative should cover:
   - What the review discovered (high-level patterns, themes)
   - What was verified vs. what was stripped
   - Key findings that remain (by severity and persona)
   - Deduplication and validation outcomes
   - Overall quality assessment

   The subagent MUST NOT emit tables, headings, finding lists, or any other
   markdown structure — structure is owned by the render scripts, and the
   subagent has no access to the report template. If it returns anything
   beyond the two blobs, discard the extra and keep only the prose.

   Tell the subagent that the council verdict is the first line of
   `verdict.txt`, decided by `rc-decide-verdict.sh`, and that it must state
   that verdict and never re-derive it from the per-agent verdicts in
   `findings.json`: one reviewer's REQUEST CHANGES does not make the council's
   verdict REQUEST CHANGES. If its TL;DR or narrative still names another
   verdict, re-dispatch it once and name the contradiction. If the second reply
   also disagrees, write neither file: the TL;DR takes the fallback in step 4,
   and the `<!-- NARRATIVE -->` marker is deleted like any section whose phase
   produced nothing.

   Read both blobs before writing them. The TL;DR is posted publicly. One that is
   garbled (`phases/delegate.md` "Garbled replies" defines it) gets the same
   treatment as a wrong verdict: one re-dispatch naming the unreadable sentence,
   then the fallback. Both faults share that one re-dispatch.

3. **Splice deterministically.** `rc-render-report.sh` streams to stdout and
   performs no stateful file edits, so filling the marker is not the model
   free-forming the report — it is a plain string substitution the
   orchestrator performs after capturing the script's output. Replace the
   single `<!-- NARRATIVE -->` line in `${session_dir}/report.md` with the
   verbatim contents of `${session_dir}/narrative.md`.

4. **Splice the TL;DR.**

   - Replace the single `<!-- TLDR -->` line in `${session_dir}/report.md`
     with the verbatim contents of `${session_dir}/comment-summary.md`.
   - It sits directly under `## Council Verdict` at the top of the report, so
     the maintainer has the outcome and a plain-language summary of it before
     any table. Do not reword it for the report — the PR comment renders the
     same file.
   - **Fallback — whenever `${session_dir}/comment-summary.md` is absent or
     empty**, replace the marker with the literal line
     `Automated review complete.`, the same fallback `rc-render-comment.sh`
     uses when the file is missing.
   - This is not a `quick`-mode special case. The file is missing in `quick`
     mode because the subagent is never dispatched, and it can be missing in
     any mode because a dispatched subagent failed, was interrupted,
     returned prose without writing it, or twice named a verdict other than
     `verdict.txt` (step 2).
   - The marker is never deleted instead: unlike every other marker it is not
     conditional on a phase having run, so an empty source is a fallback, not
     a reason to drop the section.

---

## Learnings Extraction

**Effort gate — quick mode:** If effort is `quick`, skip learnings
extraction entirely.

If `Knowledge tool:` in `${session_dir}/tracking.md` is not `none`:

a. **False positive patterns** — record stripped findings (from Step 3) and validator retractions (from Step 4). Include agent name, fabricated claim, why stripped or retracted, and validator reasoning where applicable. Leave out a retraction made only because finding's text is unreadable: nothing showed it false. For findings corrected in Step 1 but retracted in Step 4, also record as **correction failure** (agent doubled down).

b. **Positive patterns** — record validated findings that led to accepted fixes. Include file, issue, and fix applied.

c. **Evidence quality patterns** — record correction round outcomes (findings where agent's evidence was wrong but finding was real) and validator corrections (findings with inaccurate line numbers, wrong identifiers, or miscalibrated severity).

Never record anything from `${session_dir}/direction/` as a learning: the brief is private to the operator, and a knowledge tool may be shared.

Store all learnings via configured knowledge tool so future Prior Learnings queries surface them.

If no knowledge layer is configured, write learnings to `${session_dir}/learnings.txt` as human-readable record. Available to future runs via Prior Run Awareness.

### Splicing the LEARNINGS Marker

Mirror the NARRATIVE splice (see "Narrative Synthesis" above): replace the
single `<!-- LEARNINGS -->` line in `${session_dir}/report.md` with the
same learnings summary just recorded — the verbatim contents of
`${session_dir}/learnings.txt`, or a short summary of what was stored when
a knowledge tool is configured instead. A plain string substitution
performed by the orchestrator, not the model free-forming the report.

**Effort gate — quick mode:** Learnings extraction is skipped, so there is
nothing to summarize. Replace the marker with the literal line
`None recorded.` instead. The rendered report must never contain a raw
`<!-- LEARNINGS -->` HTML comment.

---

## Subsystem Analysis (Deep Mode Only)

Fills `<!-- SUBSYSTEM-ANALYSIS -->`, which the renderer leaves immediately
before `## Findings by Severity`.

**Unless effort is `deep` and `${session_dir}/subsystems.json` exists**,
delete the marker line and its trailing blank line, then move on — deep mode
is the only mode that produces a subsystem map.

Otherwise read `${session_dir}/subsystems.json` and verified findings, and
replace the marker with the subsystem tree:

```
## Subsystem Analysis

{subsystem-name} ({severity counts})
  {file1}
  {file2}

{subsystem-name} ({severity counts})
  {file1}
  {file2}          <- also in: {other-subsystem}
```

**Rendering rules:**
- Subsystem name on header line with severity counts in parentheses
  (e.g., `auth-middleware (1 CRITICAL, 2 HIGH)`).
- Files indented with 2-space indent.
- Cross-cutting files (appearing in multiple subsystems) get
  `<- also in: {other-subsystem-names}` annotation.
- Subsystems with zero findings show `(clean)` instead of counts.
- Finding counts come from verified findings, not raw agent output.
- Sort subsystems by highest severity first: subsystems with CRITICAL
  findings first, then HIGH, etc.

---

## Merge Advisories (if applicable)

Fills `<!-- MERGE-ADVISORIES -->`.

**If verification produced no merge-base advisories**, delete the marker line
and its trailing blank line.

Otherwise replace it with the advisory list. Format:

```
## Merge Advisories

These are not defects in the branch. They are
operational risks from base-branch divergence that
the maintainer should address before merging.

**1. {Advisory title}**
- **File**: `{path}`
- **Risk**: {what will happen on merge}
- **Mitigation**: {recommended action, e.g., rebase}
```

Separated from findings so they don't inflate finding count
or affect council verdict, while still reaching maintainer.

---

## Acceptance Criteria Coverage

Fills `<!-- ACCEPTANCE-CRITERIA -->`.

**When to include:** Only when `${session_dir}/linked-issues.txt` exists AND at least one linked issue has acceptance criteria. Otherwise delete the marker line and its trailing blank line — an empty heading claims a coverage check that never happened.

For each linked issue with acceptance criteria, produce coverage assessment:

1. For each criterion, scan diff (`${session_dir}/diff.patch`) and verified findings for evidence of implementation:

   - **COVERED**: diff contains code that clearly implements criterion (matching function names, route paths, test names, or variable names corresponding to criterion)
   - **PARTIALLY COVERED**: some aspects addressed but gaps remain (annotate what is missing)
   - **NOT COVERED**: no evidence of implementation in diff

2. Replace the marker with this checklist, grouped by issue:

   ```
   ## Acceptance Criteria Coverage

   ### From Issue #38: "Add user authentication"

   - [x] COVERED: Users can log in with email/password
   - [~] PARTIALLY COVERED: Session timeout is configurable
     (default set in config, no UI for changing it)
   - [ ] NOT COVERED: Password reset flow

   ### From Issue #41: "Fix logout redirect"

   (No acceptance criteria found in issue)
   ```

3. Issues with no acceptance criteria listed with "(No acceptance criteria found in issue)" — do not omit them, listing confirms they were checked. That applies within the section; when *no* linked issue has criteria there is nothing to confirm, so the marker is deleted per "When to include" above.

---

## Disposition Outcomes (Re-Review Only)

Fills `<!-- DISPOSITION-OUTCOMES -->` — all three subsections below go into
that one marker, in the order given.

**When to include:** Only when the Disposition phase ran — check
`${session_dir}/verdicts/_meta/disposition.txt` exists and its `Result:` line
reads `ran`, not `skipped`. A first-time review never reaches Disposition
(no `pr-conversation.txt` to act on — see `disposition.md` Step 1), so on a
first-time report the marker line and its trailing blank line are deleted.
The same applies when Disposition ran but all three subsections come back
empty.

All three subsections below read `findings.json`'s `provenance.disposition`
field, written by `disposition.md` Step 3. Query the array the action
actually lands in — `disposition.md` Step 4 moves both `resolved` and
`suppressed-low` findings out of `verified` into `stripped` (distinct
top-level `reason`s: `DISPOSITION_RESOLVED` vs.
`DISPOSITION_SUPPRESSED_LOW`); only `kept` findings stay in `verified`.
These are orchestrator-rendered from that structured field, the same way
Merge Advisories and Acceptance Criteria Coverage are — substituted into the
marker the renderer already emits, which sits between `## Per-Agent Verdicts`
and `## Council Synthesis`. That is the findings-context slot: the maintainer
reads what the disposition round did to the finding set before reading the
synthesis prose that interprets it.

### Resolved Since Last Review

**Skip if empty (no empty heading).** Query:
`findings.json.stripped[] | select(.provenance.disposition.action == "resolved")`
— `disposition.md` Step 4 moves these out of `verified` with
`status: "stripped"`, `reason: "DISPOSITION_RESOLVED"`, so they no longer
appear in Findings by Severity above; this section is the only place they
still surface. Frame it as independently confirmed, not taken on faith —
the maintainer claimed the fix, and the council checked the source itself:

```
## Resolved Since Last Review

**1. {.title, or the first sentence of .description}** (`{file}:{line}`, {agent})
- **Maintainer said**: "{provenance.disposition.claim}"
- **Council confirmed**: {provenance.disposition.evidence}
```

### Claimed Fixed But Still Present

**Skip if empty (no empty heading).** Query:
`findings.json.verified[] | select(.provenance.disposition.action == "kept" and .provenance.disposition.claim_verified == false)`
— this is the safety-relevant output of Disposition: the maintainer said a
finding was fixed, and the council's own re-check of the source shows it
isn't. These entries are still in `verified` at their original severity —
per `disposition.md` Step 4, "a `kept` finding is, by definition, still
present and still verified" — so they still count toward the council
verdict exactly as shown in Findings by Severity above. This section adds
the disposition context on top of that entry; it never softens it:

```
## Claimed Fixed But Still Present

**1. {.title, or the first sentence of .description}** (`{file}:{line}`, {agent}) — still counts, still blocks
- **Maintainer said**: "{provenance.disposition.claim}"
- **Still present**: {provenance.disposition.note}
```

### Suppressed LOWs

**Skip if empty.** Query:
`findings.json.stripped[] | select(.provenance.disposition.action == "suppressed-low")`
— `disposition.md` Step 4 moves these out of `verified` the same way
`resolved` findings are, with `status: "stripped"` and
`reason: "DISPOSITION_SUPPRESSED_LOW"`, so a suppressed LOW no longer
appears in Findings by Severity above and no longer counts toward any
agent's finding total (that's what makes rule 3's "not re-raising" actually
happen instead of just being noted). This note is the only place they
surface — one compact line so the suppression is visible rather than
silent:

```
{N} LOW-severity finding(s) not re-raised this round per scoping hint: "{reason}"
```

---

## Final Verdict Determination

Determine the council verdict from the **verified** finding set, in both review
modes. Severity decides it, because severity is where this module already
defines what blocks: the shipped severity pack calls CRITICAL "MUST NOT
merge" and HIGH "Blocks review", while MEDIUM "does not block merge" and LOW is
"Non-blocking". A project or user pack may redefine the levels (tracking.md
`Severity pack:`), and a `Severity override` may move a persona's findings
across the line (verify.md Step 4b); the rule below reads each finding's
severity as it stands after both.

- **REQUEST CHANGES** — one or more verified CRITICAL or HIGH findings remain.
- **APPROVE WITH ADVISORIES** — verified findings remain, but none is CRITICAL
  or HIGH; or no verified finding remains, but a dispatched reviewer returned
  no verdict (`missing_verdicts` in `findings.json` is non-empty). Advisories
  do not block merge, and a silent reviewer is not a clean pass.
- **APPROVE** — no verified findings remain, and every dispatched reviewer
  returned a verdict.

Read that off the findings, not off the reviewers' own verdicts. A reviewer may
return REQUEST CHANGES while holding nothing but MEDIUMs — the validator only
forces REQUEST CHANGES for CRITICAL/HIGH — and letting that alone set the
council verdict is how a clean changeset with two optional test-coverage notes
came back blocked. Each reviewer's own verdict still appears verbatim in the
per-reviewer table, so nothing is hidden by aggregating this way.

Discovery summary included regardless of verdict. Absent reviewers (known roles not found during discovery) and skipped reviewers (deliberately not dispatched) do not affect verdict; only a reviewer that was dispatched and returned nothing does.

**Recording it.** Run `${SCRIPTS_DIR}/rc-decide-verdict.sh ${session_dir}`
**before** `rc-render-report.sh` (SKILL.md Step 6 states this as the first
action of the phase). It applies the rule above to `verdicts/findings.json` and
writes the verdict as the single line of `${session_dir}/verdict.txt`; do not
decide or write the verdict yourself. Both renderers check `verdict.txt`
against the same rule and refuse to render a verdict the findings do not
decide, so a hand-written or stale verdict produces "Not rendered" rather than
a report. When there is no `findings.json` (the evidence check returned
`nothing_to_do`), nothing was reviewed: the script records no verdict, the
report shows "not recorded", and no PR comment can be rendered. Do not append
a verdict section to `report.md` by hand: the EXECUTION-CONTRACT limits this
step to filling the markers the renderer emits.

A report whose Council Verdict section reads "not recorded" is an empty review
only when there is no `findings.json`; otherwise the renderer would have
refused.

---

## CI Commentary

Fills `<!-- CI-COMMENTARY -->`.

The `## Forge CI Status` table is script-owned: `rc-prepare.sh` writes it to
`ci-status.txt` and `rc-render-report.sh` emits it near the top of the report,
stripping the `# UNTRUSTED` envelope and fencing the rest verbatim (check names
are forge-authored). This marker is for
the one thing no script can derive — whether the CI state changes how the
findings below should be read:

```
## CI Commentary

Two checks are failing on the head commit (`test`, `lint`). Both touch
`auth.go`, the same file as the CRITICAL finding above, so the failures and
the finding are likely the same defect.
```

Delete the marker line and its trailing blank line when `ci-status.txt` does
not exist, when every check passed, or when the failures have no bearing on
the findings. Restating the table adds nothing the maintainer cannot already
see a few lines up.

---

## Update Tracking

Update `${session_dir}/tracking.md` Phase: Report with: council verdict, learnings recorded.
