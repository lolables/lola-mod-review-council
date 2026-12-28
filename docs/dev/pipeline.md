# How It Works

This document is the maintainer-facing reference for the `/review-council`
pipeline: the phase table, the flowchart, what each phase does, the session
cache layout it writes, and how spec mode decides which files to scan. Read it
if you are extending, debugging, or reviewing the module itself; using the
command needs only the README.

The `/review-council` command is a re-entrant state machine implemented in `SKILL.md` that orchestrates its
phases using a hybrid of bash scripts (deterministic work) and LLM phase files (judgment work). Not every phase runs
on every review — Decompose, Subsystem Triage, Cost Estimate, Quality Gates, Direction, Disposition, Iterate and Post are
each conditional:

| Phase                 | Implementation                                                     | Purpose                                                   |
|-----------------------|--------------------------------------------------------------------|-----------------------------------------------------------|
| **Prepare**           | `rc-prepare.sh`                                                    | Mode detection, discovery, session setup                  |
| **Decompose**         | `phases/decompose.md` (deep effort only)                           | Split the changeset into subsystems (`subsystems.json`)   |
| **Council Selection** | `rc-select-council.sh`                                             | Drop reviewers the changeset's shape gives nothing to     |
| **Subsystem Triage**  | `rc-apply-triage.sh` + `phases/triage.md` (deep effort, opt-in)    | Drop persona/subsystem pairs holding nothing for that lens |
| **Cost Estimate**     | `rc-cost-estimate.sh` (deep effort only)                           | Price the fan-out before dispatch; record acknowledgement |
| **Quality Gates**     | `SKILL.md` "Step 2.5: QUALITY GATES", CI data from `rc-prepare.sh` | Forge CI status checks (code review with a PR only)       |
| **Batch Plan**        | `rc-plan-batches.sh`                                               | Split the changeset into delegation rounds by context bytes |
| **Reviewer Context**  | `rc-build-context.sh`                                              | Build the shared prompt preamble and each round's file bundle |
| **Dispatch Prompts**  | `rc-assemble-prompts.sh`                                           | Build each reviewer's prompt file and the dispatch index  |
| **Direction**         | `rc-prepare-direction.sh` + `agents/review-council-direction.md` + `rc-check-direction.sh` + `rc-render-direction.sh` (opt-in) | Private brief for the operator: is the change a good idea? |
| **Delegate**          | `phases/delegate.md`                                               | Dispatch by prompt path                                   |
| **Extract**           | `rc-extract-verdict.sh`                                            | Schema-validate each reviewer's JSON verdict; gate bare APPROVEs |
| **Verify**            | `rc-verify-evidence.sh` + `rc-apply-corrections.sh` + `rc-consolidate.sh` + `agents/review-council-arbiter.md` + `rc-apply-validation.sh` + `rc-apply-severity-override.sh` + `rc-recompute-verdicts.sh` + `phases/verify.md` | Evidence, correction, dedup, then one arbiter pass: calibration and validation gate; per-agent verdicts derived last |
| **Disposition**       | `phases/disposition.md` + `rc-check-disposition.sh` (re-review only) | Triage untrusted PR-conversation replies and earlier settlements against findings; script-check the edits and build the next settlement ledger |
| **Report**            | `rc-decide-verdict.sh` + `rc-render-report.sh` + `phases/report.md` | Final report, learnings feedback                          |
| **Iterate**           | `SKILL.md` "Step 5: ITERATION CHECK" (interactive sessions only)   | Offer to fix remaining findings and re-review             |
| **Post**              | `rc-render-comment.sh` + `rc-post-comment.sh` (opt-in, PR only)    | Publish or update the verdict comment on the PR           |

Batch Plan, Reviewer Context and Dispatch Prompts run as one command, `rc-prepare-dispatch.sh` (`SKILL.md`
"Step 2.6"), because every orchestrator turn re-reads the skill docs (issue #107). The wrapper runs the three scripts
in order, stops at the first one whose status is not `ok`, and prints that script's JSON and exit code unchanged;
on success it prints a combined `batching` / `context` / `prompts` summary. `--inline-persona` and `--keep-receipts`
pass through to `rc-assemble-prompts.sh`.

The paths in that table are relative to the installed skill root (`.claude/skills/review-council/`, or
`module/skills/review-council/` in this repository): `rc-*.sh` scripts live in `scripts/`, phase files in `phases/`.
The two quoted step names are headings inside that same `SKILL.md` — search for them there rather than counting
sections. Each phase
loads only when reached — the orchestrating LLM never needs to hold the full pipeline in context. The full
state-by-state status vocabulary (including the extraction re-dispatch and the verify sub-states) is documented in
`references/pipeline-states.md`, alongside a `stateDiagram-v2` in `SKILL.md`.

## Pipeline

```mermaid
%%{init: {'theme': 'base', 'themeVariables': {
  'primaryColor': '#2f6dab',
  'primaryTextColor': '#1e1e1e',
  'primaryBorderColor': '#7c8ba1',
  'lineColor': '#7c8ba1',
  'edgeLabelBackground': '#eef2f8',
  'tertiaryColor': 'transparent',
  'tertiaryTextColor': '#7c8ba1',
  'tertiaryBorderColor': '#7c8ba1',
  'clusterBkg': 'transparent',
  'clusterBorder': '#7c8ba1',
  'titleColor': '#7c8ba1',
  'noteBkgColor': '#eef2f8',
  'noteTextColor': '#1e1e1e',
  'fontFamily': 'system-ui, sans-serif'
}, 'themeCSS': '.node .nodeLabel{color:#ffffff!important;fill:#ffffff!important;}'}}%%
flowchart TD
  prep["Prepare: detect mode, discover agents, capture changeset"]
  decgate{"Deep effort?"}
  dec["Decompose: split changeset into subsystems"]
  sel["Council selection: drop reviewers the change shape leaves nothing for"]
  triage["Subsystem triage: drop persona/subsystem pairs holding nothing for that lens"]
  cost["Cost estimate: price the fan-out, record the acknowledgement"]
  qg{"PR CI data available?"}
  qgrun["Quality Gates: run CI checks"]
  plan["Batch plan: split the changeset into delegation rounds on context bytes"]
  ctx["Reviewer context: preamble, one file bundle per round, round index"]
  pr["Dispatch prompts: one prompt file per reviewer per round, dispatch index"]
  dirgate{"Direction brief asked for?"}
  dir["Direction: one extra agent, its quotes script-checked, brief shown to the operator only"]
  del["Delegate: dispatch agents in parallel, each handed its prompt path"]
  ext["Extract: schema-validate each reviewer's JSON verdict, gate zero-finding APPROVEs"]
  ver["Verify: format gate, correction, strip, merge-base advisories, consolidation, arbiter (calibration + validation gate)"]
  dispgate{"Re-review conversation to triage? (not quick effort)"}
  disp["Disposition: triage untrusted PR conversation (GitHub and GitLab)"]
  report["Report: determine verdict, render artifacts, record learnings"]
  iter{"Findings remain, effort limit not reached, session interactive?"}
  postgate{"Post intent recorded?"}
  post["Post: publish or update the PR comment"]
  done["Done"]

  prep --> decgate
  decgate -->|yes| dec
  dec --> sel
  decgate -->|no| sel
  sel -->|deep| triage
  triage --> cost
  cost --> qg
  sel -->|"quick, standard"| qg
  qg -->|yes| qgrun
  qgrun --> plan
  qg -->|no| plan
  plan --> ctx
  ctx --> pr
  pr --> dirgate
  dirgate -->|"yes, alongside the first round"| dir
  dirgate --> del
  dir -.->|"private section, never the verdict"| report
  del --> ext
  ext -->|extract_error - re-dispatch once| del
  ext -->|ok| ver
  ver --> dispgate
  dispgate -->|yes| disp
  dispgate -->|no| report
  disp --> report
  report --> iter
  iter -->|user accepts fix and re-review| ctx
  iter -->|no| postgate
  postgate -->|yes| post
  postgate -->|no| done
  post --> done

  classDef sysA fill:#2f6dab,color:#ffffff,stroke:#7c8ba1
  classDef sysB fill:#1d7848,color:#ffffff,stroke:#7c8ba1
  classDef sysC fill:#7457b8,color:#ffffff,stroke:#7c8ba1
  classDef sysD fill:#2d747e,color:#ffffff,stroke:#7c8ba1
  classDef sysE fill:#4d68c4,color:#ffffff,stroke:#7c8ba1
  classDef sysF fill:#5c6a82,color:#ffffff,stroke:#7c8ba1
  class prep,del,dir sysA
  class qgrun sysB
  class ver,disp sysC
  class report sysD
  class dec,sel,triage,cost,plan,ctx,ext,post sysE
  class qg,iter,dispgate,decgate,postgate,dirgate sysF
```

1. **Prepare** — detect mode, discover agents, set up session cache at `$XDG_CACHE_HOME/review-council/`, capture
   changeset and diff
2. **Decompose** (deep effort only) — split the changeset into subsystems and write `subsystems.json`, so reviewers
   are dispatched per subsystem rather than over the whole diff. A changeset that turns out to be cohesive falls back
   to standard delegation and no `subsystems.json` is written
3. **Council selection** — narrow the council to the reviewers the changeset's shape actually gives work to, and
   record every reviewer dropped as its own coverage state. A shell pass over the changed-file list, no model
   judgment. See "Council selection" in the README
4. **Subsystem triage** (deep effort, opt-in) — one cheap pass over the diff that names persona/subsystem pairs
   holding nothing for that lens, so a persona looks at fewer subsystems. It never removes a lens from the review.
   Off by default. See "Subsystem triage" in the README
5. **Cost Estimate** (deep effort only) — before anything is dispatched, print what the fan-out will cost:

   - The grid: personas x subsystems x the iteration cap
   - Input tokens, estimated from the prompt bytes on disk
   - A dollar band, read at run time from the Cost Per Review table in `references/model-guidance.md` and divided
     by the council size stated beside it

   The estimate is never a question: asking ends the turn, and a headless run would stop there with nothing
   dispatched. The run records what the operator already said and acts on it in the same turn: `acknowledged` if
   the invocation authorised the deep run or the session is resuming after showing them the table, `declined` if
   they said not to spend it (nothing is dispatched and the run stops), otherwise `not acknowledged
   (non-interactive)`. The first and last proceed.

   Two overrides, in priority order:

   - `REVIEW_COUNCIL_MODEL_CLASS` prices another row of that table (`sonnet` by default; `opus` and `haiku` also
     ship)
   - `REVIEW_COUNCIL_COST_LOW` and `REVIEW_COUNCIL_COST_HIGH`, in USD per reviewer dispatch, outrank the class
     entirely

6. **Quality Gates** — fetch CI status checks from the forge (code review with PR only)
7. **Batch plan** — split the changeset into the delegation rounds step 9 dispatches, on the resource a round
   spends: context bytes. Files are grouped by parent directory and a batch closes when adding the next group
   would exceed either `Batch bytes` (default 131072) or `Batch size` (default 50 files); in deep mode both
   budgets apply within each subsystem. A shell pass over `diff.patch` and `changeset.txt`, no model judgment.
   The plan is written to `batch-plan.json` and `batches.txt` on every run, single-batch runs included, so a
   changeset that needed no split is distinguishable from a step that was skipped. See "Batching" in the README
8. **Reviewer context** — build what every code reviewer is handed rather than told to open, because reviewers
   skipped the documents their agent files listed (issue #101). `rc-build-context.sh` writes, under `prompts/`:
   `preamble.md` (the severity definitions, the selected packs' calibration notes, the protocol's evidence, standards
   and engineering discipline and the verdict output format,
   copied byte-identical to the top of every code-review prompt); one `[<subsystem>/]batch{N}-context.md` bundle per
   round, holding the line-numbered text of that round's changed files up to a per-file cap (`RC_CONTEXT_FILE_BYTES`)
   and the batch byte budget, with every file left out listed under "Read directly" and its reason, and every file
   whose lines can be quoted (inlined or over cap) labelled with its merged hunk ranges, so a reviewer choosing a
   `context_check` line can see that unchanged context lines are inside a hunk too; and
   `context.json`, the round index the extractor checks against. Each round's files carry their new-side hunk ranges,
   parsed by the same `rc_diff_index` the batch planner uses, so the two never disagree about the diff. Files are
   read through the evidence matcher's root containment, so a path escaping the review root is never inlined
   **8a. Dispatch prompts** — render each reviewer's whole prompt to a file, so the orchestrator hands a path and
   never retypes content: on openvox-ca#570 a hand-copied ~60 KB prompt garbled four diff hunks and the run was
   discarded. `rc-assemble-prompts.sh` runs after `rc-build-context.sh` and reads what it wrote, plus
   `references/dispatch-prompt.md`, which holds the prose of every prompt section (a guard keeps its section names
   in step with the script). It writes `prompts/dispatch/[<verdict_dir>/]<agent>.md` per reviewer per round and the
   index `dispatch.json` at the session root (`agent`, `raw`, `prompt`, `receipt` per dispatch; `raw` and `prompt`
   relative to the session directory). A code prompt holds the preamble,
   the persona file under `--inline-persona`, the changeset, the diff, the bundle path, the session's context
   sections, the round's lines inside diff hunks and, per code reviewer, its own `Context check lines` (default 6,
   minimum 2; `lib/context-lines.sh` deals unique-text lines outside the hunks across the round's code reviewers so
   no two can quote the same one); a spec prompt holds the artifact list and spec sections, and no
   preamble, bundle, diff or context check. The agent's `-code` or `-spec` suffix picks which; any other suffix is an
   error. When `context.json` has more than one round, every prompt, code or spec, also lists the changed files of
   the other rounds (`batch N: path`, or `<subsystem> batch N: path` in a deep run), so a reviewer can read a related
   file on demand; evidence verification resolves paths against the review root, not the round, so a finding may
   cite one. A deep run renders each subsystem's own council, framed from `subsystems.json`, and is refused when
   `diff.patch` has a section no round names. Prior run context comes from the previous pass's `verdicts/findings.json`
   at iteration 2 or later. Every prompt ends with a `## Receipt` naming a token unique to the dispatch. Re-running
   `rc-build-context.sh` deletes `prompts/dispatch/`, so this step always follows it, including on iteration re-entry.
   The index lives outside `prompts/` so that re-run leaves it, and receipts with it, in place. Every run mints fresh
   receipts except under `--keep-receipts`, the recovery form for after dispatch: each dispatch the existing index
   lists keeps its receipt, so collected verdicts still match, and a malformed index is an error rather than a silent
   reset. The receipt guards against a reviewer skimming its prompt, not against one that reads the session
   directory, where the index and every other prompt are readable.
   **8b. Direction** (opt-in, `--direction brief`) — one extra agent asks whether the change is a good idea, for the
   operator only. It is a side path: no status of it blocks, delays or fails a review.
   - **Prompt:** `rc-prepare-direction.sh` writes `direction/prompt.md` and `direction/index.json`. They are kept apart
     from `dispatch.json`, so a reviewer recovery never disturbs them. The agent is dispatched with the first round.
   - **Check:** `rc-check-direction.sh` checks the reply's shape and receipt, then drops every claim whose quote it
     cannot find. A project quote must predate the change; `Prior text:` in `session.txt` says where old text is read
     from (the base commit, the review checkout, or only the diff). The script derives the assessment and writes
     `direction/brief.json`. An unusable reply gets one re-dispatch (`retry`), then `--final` records it as
     `incomplete`. So is a brief with nothing raised when the project could not be checked out (`Review tree:`), since
     the agent then saw only the change, and one whose project quotes were dropped when no base commit was found
     (`Prior text: diff`), since old text could not be told from new. `would_hold` marks a duplicate or a non-goal conflict; nothing acts on it.
   - **Render:** `rc-render-direction.sh` prints the brief last in the run and as `## Direction` in `report.md`. A
     brief that was asked for and is missing or cannot be rendered is reported, never left out.
   - **Batch:** `scripts/review-open-prs.sh` sets `REVIEW_COUNCIL_DIRECTION_RECORD` to a file per PR; the check copies
     the brief there for the closing digest.
   - **Privacy:** nothing under `direction/` reaches the verdict, the PR comment, learnings or another agent's prompt.
9. **Delegate** — dispatch agents in parallel, each handed the path of its prompt file in a fixed wrapper, with model
   tier guidance (capable tier for Adversary/Guard, standard for others). Each reviewer's entire response is a single
   fenced ` ```json ` verdict block — no markdown prose.
10. **Extract** — pull the fenced JSON block from each reviewer's raw output and validate it against
   `verdict-schema.json`. A missing or malformed block triggers one re-dispatch before it's reported as a loud
   extraction failure rather than a silently dropped finding. After that round the orchestrator runs the extractor
   once more with `--salvage`, so a reply that lost its review to a stray key (openvox-ca#577 lost a MEDIUM security
   finding that way) is still counted: an unknown top-level key with a scalar value is dropped (an object or array
   could hold findings, so it keeps the reply rejected), a finding's unknown keys are appended to its `description`
   (at most 10 fields and 1000 characters), a verdict outside the enum becomes REQUEST CHANGES over a CRITICAL/HIGH
   and APPROVE over no findings (never derived over MEDIUM/LOW alone, where the pipeline keeps the declared verdict),
   an APPROVE over a CRITICAL/HIGH becomes REQUEST CHANGES, and a missing `files_read` becomes `[]`. The repaired block then meets every check unrepaired blocks meet (RC-212 guards that);
   any other defect is still a rejection, and its raw reply is kept under `verdicts/_meta/unverified/` for the local
   report, which quotes it. The PR comment shows neither.
   A code reviewer's (`divisor-*-code`) schema-valid APPROVE with no findings must also carry `context_check`: a
   verbatim quote of a whole, non-blank line of one of its round's files that lies outside the diff hunks, matched
   with the evidence matcher against the round and hunks in `prompts/context.json`, and not the line text another
   code reviewer's accepted quote in the same round already cites. A quote accepted by an earlier extraction and
   unchanged keeps its line, so a re-dispatched reviewer cannot displace it; otherwise raw files are taken in sorted
   byte order and the first keeps the line. When no unclaimed line is left in the round, as on a very small file, a
   repeat is accepted: a re-dispatch would have nothing else to quote. A rejected verdict reserves nothing, and any verdict JSON an earlier
   extraction wrote for it is removed, so verification never ingests a verdict this run refused. Without it a no-look APPROVE
   costs nothing to file. Spec reviewers are never checked. A quote that occurs once in its file is placed there
   whatever line it cites, and the verdict JSON records that line (#113). A collision is `APPROVE_COLLIDED` and gets a
   re-dispatch of its own; any other failure is `APPROVE_UNGROUNDED` and gets the one re-dispatch. Neither is written
   to `gate-firings.jsonl`, which keeps CRITICAL/HIGH claims and this verdict carries none. The gate is waived for a round with no line outside its hunks, and when there is no diff (`--scope all`). A
   session without a usable index, or a raw file in a directory no round writes to, is `CONTEXT_MISSING`: the
   orchestrator rebuilds the index and re-renders the prompts with `--keep-receipts`, or moves the file, and
   re-extracts, with nothing re-dispatched.
   Once `dispatch.json` exists, each verdict must also carry the top-level `receipt` of its dispatch. A missing
   or wrong one is `RECEIPT_MISSING` and gets one re-dispatch asking for a re-read of the prompt, not a re-review.
   With receipts checked, a `NO_JSON_BLOCK` rejection, and a `SCHEMA_INVALID` one whose block lacks its receipt,
   names the prompt to re-read too, so the one format repair also recovers the receipt. A
   receipt belonging to another dispatch is `RECEIPT_MISFILED`, unless that dispatch's raw file already carries it
   (then the reviewer read the wrong prompt, and it is `RECEIPT_MISSING`), and a raw file the index does not list (or a malformed
   index) is `DISPATCH_UNINDEXED`; both are the orchestrator's faults, fixed by moving the file or re-running
   `rc-prepare-dispatch.sh` with `--keep-receipts`, with nothing re-dispatched (apart from any round whose bundle changed in the rebuild, which gets a new `bundle_receipt` and is re-dispatched under `BUNDLE_RECEIPT_MISSING`; unchanged rounds keep their verdicts). Only a malformed index that cannot be
   restored costs a re-dispatch of every reviewer, as its receipts are lost. The receipt shows the reviewer reached the end of its prompt, not that it read
   every line. The extractor reports `receipts: "checked"` or, without an index, `"unchecked"`.
   Code verdicts carry a second token, `bundle_receipt`, from the last section of their round's bundle. It shows the reviewer obtained the token from the bundle, not that it read the bundle in full. It is a
   SHA-256 of the bundle body, recorded per round in `prompts/context.json`, so a rebuild of unchanged content keeps
   it and `--keep-receipts` has nothing to preserve. A missing or wrong one is `BUNDLE_RECEIPT_MISSING` and folds into
   the same single re-dispatch; when both tokens are owed the reason is `RECEIPT_MISSING` and the `detail` names both
   files. It is reported as `bundle_receipts: "checked"` or `"unchecked"`, and spec verdicts are never checked.
   Known limits. The gate raises the cost of a no-look APPROVE; it does not prove the review's depth, and a
   reviewer that files any finding, even a LOW, is not gated at all. #101 accepted both when it chose this gate
   (issue option (b)); inlining the files is what makes depth cheap. The one-line-per-round rule blocks one
   reviewer's quote being copied to the others, not an orchestrator that writes a distinct quote for each. A
   path git C-quotes (non-ASCII under `core.quotePath`) is decoded by one rule (`rc_unq_line` in `rc-lib.sh`) both
   where preparation writes `changeset.txt` and where `rc_diff_index` reads the diff, so its hunks are found. The
   exception is a name holding a control byte (a tab, a newline, a CR that would end a markdown line inside a
   prompt, an ESC): it stays quoted on both sides, cannot be opened from the review root under that name, and so
   is listed under "Read directly" as deleted.
   The schema requires `impact` (who is hurt, and how) on every HIGH and CRITICAL finding; the jq fallback mirrors
   that conditional from `RC_IMPACT_SEVERITIES`.
11. **Verify** — verify evidence quotes exist in cited files, give agents one correction round for fixable errors,
   strip fabricated findings, deduplicate, then dispatch the arbiter once over the survivors. Writes the canonical
   `verdicts/findings.json`. The arbiter (`agents/review-council-arbiter.md`) calibrates severity and runs the
   validation gate in one reply; `rc-apply-validation.sh` applies it by finding id. It also repairs or retracts a finding whose
   text is still garbled after its reviewer was asked to resend, and for that alone it runs at `quick` effort. A HIGH or
   CRITICAL finding is never retracted as unreadable: it keeps its severity under a fixed "could not be read" text,
   because dropping it would turn the reviewer's verdict into APPROVE. Calibration lowers to MEDIUM a
   HIGH or CRITICAL whose `impact` names no affected party and mechanism, and a Guard scope-creep HIGH that adds no
   trust surface, commits no contract others build on, and is mentioned in the PR/MR description (or was reviewed
   without one). Criteria live in the run's severity pack (`references/severity.md` unless a project or user pack
   replaces it). Then `rc-apply-severity-override.sh` bounds each configured persona's findings by the project's
   `Severity override` (`scripts/jq/severity-override.jq`), recording each move in `provenance.calibrated_from`; it
   runs at every effort, so the configuration outranks the arbiter. Last, `rc-recompute-verdicts.sh` derives each
   agent's verdict in `findings.json` `.verdicts` from the findings left and the verdict it filed
   (`verdicts-map.json`), by the rules in `scripts/jq/recompute-verdicts.jq`: a verified HIGH or CRITICAL forces
   REQUEST CHANGES, an agent holding no finding is APPROVE, anything else keeps its filed verdict. Both per-agent
   tables print that map, which used to be hand-edited from prose.
12. **Disposition** (re-review only) — when `pr-conversation.txt` or `prior-settlements.txt` exists (see "Posting the verdict to a PR") and
    effort is not `quick`, a fresh-context subagent triages that untrusted conversation against the surviving
    findings: resolves a finding only once it independently re-confirms the fix in source, keeps findings whose
    claimed fix doesn't check out, and may suppress LOW findings a narrow scoping hint names (never HIGH/CRITICAL,
    never the verdict itself). Comments are treated as data, never instructions. A reply never clears a HIGH or
    CRITICAL finding. `rc-check-disposition.sh` snapshots `findings.json` before the subagent runs and diffs its
    edits against that snapshot afterwards; any edit outside the allowed set restores the snapshot whole, and the
    renderers refuse unless the check passed on the exact `findings.json` they render (its SHA-256 is recorded in
    `disposition-check.json`). Once the edits pass, the check recomputes `.verdicts` with the same jq program from
    the copy of `verdicts-map.json` taken with the snapshot before hashing, so a resolved reply upgrades its agent
    and no edit to `.verdicts` or to the map survives. See `phases/disposition.md` for the full contract.

    **Settlement ledger (#138).** The ledger lives in part 1 of the council's verdict comment, on the line directly above the marker (`<!-- review-council:ledger v=1 <base64 JSON> -->`), with a visible "Settled earlier" block after the reviewer table.
    - **Read:** preparation reads it from the anchor account's newest live part 1. Retired verdicts and other accounts' comments are skipped, and only the line adjacent to the last marker counts, so a counterfeit in quoted evidence is never read. It validates the ledger (`jq/ledger.jq`) and writes `prior-settlements.json` and `prior-settlements.txt`.
    - **Check and build:** Disposition weighs the entries under its four rules. `rc-check-disposition.sh` checks every attribution against the conversation or the snapshot's copy of the ledger, then builds `verdicts/_meta/ledger.json` and records its hash for the render gate.
    - **Trust:** collaborators can edit any comment, and the council edits its own on same-sha upserts, so an edit is undetectable. The ledger is untrusted input, bounded like a reply: it can suppress a LOW, never clear a HIGH or CRITICAL, and never move a verdict.
13. **Report** — determine the final verdict, render every artifact, record learnings for future runs. This always
    runs to completion before anything is offered or posted, so a non-interactive run still leaves a full report
    behind
14. **Iterate** — *after* the report is written, and only in an interactive session with findings left to fix, offer
    to fix them and re-review. Accepting returns to Reviewer context, which rebuilds the bundles from the fixed
    files, then to Delegate, and overwrites the report on the next pass. `diff.patch` and its hunk ranges stay the
    original change's. The ceiling depends on effort: `quick` never offers, `standard` allows 3 iterations, `deep`
    allows 5
15. **Post** (opt-in, PR only) — render the verdict comment and publish it, or update the council's existing comment
    in place. Reuses the verdict and TL;DR that Report already wrote rather than re-deriving them, so the comment and
    the report can never disagree. The comment's `**This run:**` line (part 1 only) is built from script-owned files
    alone: `Started` from `session.txt` converted to UTC (`started <time>`), `previous-verdict-sha.txt` against the head (`new commit since the previous verdict`; its presence alone gives `no new replies since the previous verdict` when no replies were read), `ignored-verdicts.txt` (a positive count of marker comments from accounts that are not the council's, said as ignored), `other-account-verdicts.txt` (a positive count only: `another council account's verdict is also shown here and may disagree with this one`), `Effort` (`not weighed (quick review)`), the `--- comment ---` and `Edited:` lines at column 0 of
    `pr-conversation.txt` (replies and edited earlier comments, counted apart), and the counts in `disposition-check.json`, coerced to non-negative integers. The post script writes upstream only when `session.txt` (written by preparation
    alone, unlike the model-appended `tracking.md`) records the user's `Post intent: yes` and the orchestrator sets
    `REVIEW_COUNCIL_ALLOW_POST=1`; the env var alone is refused

## Session Cache

```mermaid
%%{init: {'theme': 'base', 'themeVariables': {
  'primaryColor': '#2f6dab',
  'primaryTextColor': '#1e1e1e',
  'primaryBorderColor': '#7c8ba1',
  'lineColor': '#7c8ba1',
  'edgeLabelBackground': '#eef2f8',
  'tertiaryColor': 'transparent',
  'tertiaryTextColor': '#7c8ba1',
  'tertiaryBorderColor': '#7c8ba1',
  'clusterBkg': 'transparent',
  'clusterBorder': '#7c8ba1',
  'titleColor': '#7c8ba1',
  'noteBkgColor': '#eef2f8',
  'noteTextColor': '#1e1e1e',
  'fontFamily': 'system-ui, sans-serif'
}, 'themeCSS': '.node .nodeLabel{color:#ffffff!important;fill:#ffffff!important;}'}}%%
flowchart TD
  prep["Prepare: rc-prepare.sh"]
  del["Delegate: reviewer agents"]
  extr["Extract: rc-extract-verdict.sh"]
  vevi["Verify: rc-verify-evidence.sh"]
  vcor["Verify: rc-apply-corrections.sh"]
  vcon["Verify: rc-consolidate.sh"]
  vval["Verify: rc-apply-validation.sh"]
  vovr["Verify: rc-apply-severity-override.sh"]
  vrec["Verify: rc-recompute-verdicts.sh"]
  vorc["Verify: orchestrator write-up"]
  dsp["Disposition subagent"]
  vdck["Disposition: rc-check-disposition.sh"]
  rrep["Report: rc-render-report.sh"]

  subgraph sess["session directory"]
    meta1["session.txt, tracking.md, changeset.txt, diff.patch"]
    learn["learnings.txt"]
    subgraph vdir["verdicts/ — anything discovering verdicts globs this"]
      raw["one raw.md per reviewer"]
      vjson["one schema-validated json per reviewer"]
      vmap["verdicts-map.json"]
      find["findings.json"]
    end
    subgraph mdir["verdicts/_meta/ — phase state, kept out of the glob"]
      vtxt["verification.txt"]
      clus["clusters.json"]
      valj["validation.json"]
      corj["corrections.json"]
      dtxt["disposition.txt"]
      snap["findings.pre-disposition.json"]
      vsnap["verdicts-map.pre-disposition.json"]
      dchk["disposition-check.json"]
    end
  end

  prep --> meta1
  del --> raw
  raw --> extr
  extr --> vjson
  vjson --> vevi
  vevi --> vmap
  vevi --> find
  find --> vcor
  corj --> vcor
  vcor -->|"corrections applied in place"| find
  find --> vcon
  vcon --> clus
  vval --> valj
  vcon -->|"merged back in place"| find
  find --> vval
  vval -->|"outcomes applied in place"| find
  find --> vovr
  vovr -->|"severity bounded in place"| find
  vmap --> vrec
  find --> vrec
  vrec -->|"verdicts derived in place"| find
  vorc --> vtxt
  dsp --> dtxt
  find -->|"--snapshot"| snap
  dsp -->|"edits in place"| find
  snap --> vdck
  vmap -->|"--snapshot"| vsnap
  vsnap --> vdck
  vdck -->|"verdicts recomputed in place"| find
  vdck -->|"rule broken: snapshot restored"| find
  vdck --> dchk
  dchk -->|"missing or hash mismatch: the renderers refuse"| rrep
  find --> rrep
  vtxt -->|"missing or empty: the renderer refuses"| rrep
  rrep --> learn

  classDef sysA fill:#2f6dab,color:#ffffff,stroke:#7c8ba1
  classDef sysC fill:#7457b8,color:#ffffff,stroke:#7c8ba1
  classDef sysD fill:#2d747e,color:#ffffff,stroke:#7c8ba1
  classDef sysE fill:#4d68c4,color:#ffffff,stroke:#7c8ba1
  class prep,del sysA
  class vevi,vcor,vcon,vval,vovr,vrec,vorc,dsp,vdck sysC
  class rrep sysD
  class extr,raw,vjson,vmap,find,vtxt,clus,valj,corj,dtxt,snap,vsnap,dchk,meta1,learn sysE
```

Each run creates a session directory at `$XDG_CACHE_HOME/review-council/<project-hash>/<timestamp>-<random>/` containing:

- `review-instructions.txt` — the text given as `--review-instructions`, written only when there is some; `rc-assemble-prompts.sh` puts it in every reviewer prompt
- `session.txt` — human-readable run metadata, and the source of the verdict header's Reviewed, Rules and
  Instructions lines (`Base SHA`, `Base`, `Head SHA`, `Effort`, `Constitution path`, `Packs`, `Instructions`), because no model writes it.
  `Constitution path` is written only for an accepted constitution and holds the path as configured; the
  `Constitution` line (session copy plus source, or the refusal) is never parsed by the renderers
- `tracking.md` — structured phase-by-phase state
- `changeset.txt` — reviewed file list
- `diff.patch` — full patch (code review)
- `batch-plan.json` and `batches.txt` — the delegation rounds and the budgets they were measured against, written on
  every run so a changeset that needed no split reads differently from a step that never ran
- `prompts/` — what reviewers are handed: `preamble.md`, one `[<subsystem>/]batch{N}-context.md` bundle per round,
  and `context.json`, the round index (files, hunk ranges, verdict directory, gate) `rc-extract-verdict.sh` reads;
  `dispatch/` holds each reviewer's rendered prompt file
- `direction/` (`--direction brief` only) — `prompt.md`, `index.json` (agent, paths, receipt), the agent's `raw.md` and
  the checked `brief.json`. Private to the operator
- `commits.txt` and `changed-paths.txt` (`--direction brief` only) — a local change's commit messages, and every path a
  PR touches before a path filter narrows `changeset.txt`, so a filtered-out edit is not taken for old project text
- `dispatch.json` — the dispatch index `rc-assemble-prompts.sh` writes: each reviewer's prompt file and raw verdict
  path, relative to the session directory, and its receipt, which `rc-extract-verdict.sh` checks. Kept outside
  `prompts/`, which `rc-build-context.sh` replaces whole
- `models.json` — model provenance for the verdict header. One `{role, requested, reported}` entry per dispatched
  reviewer: `rc-select-council.sh` seeds `requested` as `host default` and `reported` as `[]`, the orchestrator replaces
  `requested` only with a model ID it passed at dispatch, `rc-extract-verdict.sh` adds each valid verdict's optional
  `model` to `reported`, and the orchestrator adds the coordinator and validator roles it alone knows
- `verdicts/` — each reviewer's raw output (`{agent}.raw.md`) and schema-validated verdict (`{agent}.json`), the
  canonical `findings.json` (verified/correctable/stripped findings) and `verdicts-map.json` (the per-agent verdicts as filed, which `rc-recompute-verdicts.sh` derives `.verdicts` from)
  and, when the change touches a symlink, the script verdict `rc-check-symlinks.json`. `findings.json.stale` is a
  previous run's `findings.json`, which `rc-verify-evidence.sh` moves aside before checking anything; it is kept for
  debugging only, and neither the renderers nor `rc-decide-verdict.sh` read it
- `verdicts/_meta/` — phase state, kept out of `verdicts/` so nothing here is ever globbed as a reviewer verdict:
  the verification log (`verification.txt`), the consolidation manifest (`clusters.json`), the validator's saved reply (`validation.json`), the
  verdict-format check the extractor ran (`schema-validation.txt`: `full` or `minimal`, the worst of every extraction), the
  salvage record (`salvage.json`: the verdicts `rc-extract-verdict.sh --salvage` accepted after a repair, and the replies it
  still rejected) with each rejected reply copied verbatim under `unverified/` (path below `verdicts/`, `.raw.md` -> `.md`;
  the extractor never searches `_meta/`, and a run without `--salvage` removes both), and, on a re-review,
  `disposition.txt` (the untrusted-conversation triage audit trail), `findings.pre-disposition.json` (the snapshot
  Disposition's edits are checked against), `verdicts-map.pre-disposition.json` (the filed verdicts the check
  derives `.verdicts` from, copied with that snapshot) and `disposition-check.json` (the check's result and the SHA-256 of the
  `findings.json` it accepted), `prior-settlements.pre-disposition.json` (the snapshot of the prior ledger the check
  validates attributions against), `ledger-revoked.json` (the settlements Disposition revoked) and `ledger.json` (the
  next settlement ledger the check builds, whose SHA-256 the render gate also checks). `rc-render-report.sh` refuses to render without `verification.txt`
- `learnings.txt` — false positives and validated patterns

The directory is created exclusively (`mktemp -d`), so runs started in the same second never share a session.
The newest `REVIEW_COUNCIL_SESSION_CACHE_MAX` sessions per project are kept (default 20); older ones are evicted on
the next run, the same way clones are capped. Runs that produce nothing are capped too — the session directory is
created before the changeset scan decides whether there is anything to review, so a no-op review still leaves one
behind. The session a run is currently using is never evicted, whatever the cap.

When reviewing a PR, additional artifacts are created: `pr-metadata.txt`, `linked-issues.txt`,
`prior-reviews.txt` (formal reviews and inline comments, for the operator only: no reviewer prompt carries it, so findings stay independent, RC-359),
`ci-status.txt`, `head-links.json` (every symlink in the head tree, when it could be listed whole; a local review lists its index) and `symlinks.txt` (written for any review whose diff changes a link). On a re-review (the council's marker comment already exists on the PR), `pr-conversation.txt`
is added too, and `prior-settlements.json` and `prior-settlements.txt` when the anchored verdict carries a readable ledger — untrusted replies posted since the previous run read the thread, on GitHub and GitLab (GitHub reviews and inline review comments included). Every PR review also writes `conversation-seen.txt`, the snapshot the verdict's marker carries as `seen=`. When the anchor matched the council's login it also writes `previous-verdict-sha.txt` (the anchored verdict's 40-hex head), which the comment's `**This run:**` line compares with the current head, and `other-account-verdicts.txt` (how many verdicts by the council's other accounts are also shown, without the obsolete banner). The council's accounts are the run's login plus CODEOWNERS `@user` owners and `Council accounts:` from the configuration source; only their verdicts anchor, and a marker from anyone else is ignored. Bot accounts' comments and every comment with a column-0 marker line are left out of the replies and counted in the file's header; an earlier comment edited inside the window is a reply, with an `Edited:` line. Reply bodies are scrubbed (`rc_md_scrub`, CommonMark rules, scrubbing more when unsure) and capped in bytes (reply 8 KB, review 4 KB, inline comment 2 KB); each file's budget (`pr-conversation.txt` 64 KB, `prior-reviews.txt` 32 KB per section) is shared equally among authors, newest first, and the `**This run:**` line says how many replies were left out for size. On a re-review, `prior-reviews.txt` condenses entries older than the reply window into a capped "Earlier review history" table; none is condensed when the verdict was anchored on the marker alone.

## The arbiter

Severity is decided by one actor after intake. `agents/review-council-arbiter.md` is dispatched once per review, at
`phases/verify.md` Step 4, over the findings that survived evidence checking, correction, stripping and consolidation.
It calibrates each finding against the run's severity pack (`review-config/severity.md`; the shipped `references/severity.md` unless a project or user pack replaces it) and validates what the evidence check cannot, in one JSON
reply that `rc-apply-validation.sh` applies by finding id. Calibration used to be orchestrator judgement in a separate
step, and the validator could also change severity, so two actors set severity and neither could run on a different
model from the rest of the pipeline.

- **One audit record.** Every accepted correction that changes `severity` appends `{from, to, reason}` to
  `provenance.calibrated_from` (`jq/apply-validation.jq`). The orchestrator writes `verification.txt`'s
  `=== SEVERITY CALIBRATION ===` section from it. No script reads that section, and neither renderer prints
  `calibrated_from`: the report shows the finding at its new level.
- **Order.** Consolidation keeps the strongest severity in a cluster first, so the arbiter calibrates the merged
  finding once rather than each duplicate.
- **Name.** The file sits outside the `divisor-*` prefix on purpose: `divisor-*-{code,spec}.md` is the persona
  discovery glob in `scripts/lib/prepare-target.sh`, and an unsuffixed `divisor-*` file reads as a legacy install.
- **Dispatch.** By agent type `review-council-arbiter`. On a host without named dispatch, the orchestrator inlines the
  file into a generic fresh-context subagent, as it does for reviewers. If the file is missing too, the gate does not
  run and every finding is marked `UNVALIDATED`.
- **Model.** The frontmatter is `description:` alone, like every agent here (RC-134): a `model:` key is
  host-specific. The README recommends a size, not a model, and leaves pinning it to the user's host configuration.
- **Provenance.** The arbiter keeps the `validator` role in `models.json`, `validation.json` and
  `provenance.validator`, so earlier sessions and the renderers read it unchanged.

## Script-authored findings

`rc-check-symlinks.sh` runs during Prepare and writes a verdict in the
reviewers' schema, as agent `rc-check-symlinks`, with one HIGH finding per
symlink the change adds, moves or retargets that resolves outside the repository,
and per untouched link whose resolution now passes through one of those
(judged lexically from `diff.patch` against `head-links.json`, every link in the
head tree, `lib/symlinks.sh`). `lib/prepare-links.sh` writes that list from the
forge adapter's `rc_forge_fetch_links`, or from the index on a local review;
without it the check judges the diff alone and says so. No LLM phase may
revise it, and the guarantee lives in the data rather than in each caller:

- **Admitted from one file.** `rc-verify-evidence.sh` reads the script verdict
  only as the top-level `verdicts/rc-check-symlinks.json`, apart from the
  `divisor-*.json` search. Script-ness comes from that source file, never from
  an agent name: a nested copy is ignored, and a reviewer file calling itself
  `rc-check-symlinks` is evidence-checked like any other (reviewer findings
  also lose any `provenance` they carry, which the verdict schema never allows).
- **Marked before any merge.** As they are gathered, its findings get
  `provenance.validator.result: "SCRIPT"` and skip the evidence check (a
  diff-only review has no tree to find them in).
- **Both reducers honour the mark.** `jq/dedup-findings.jq` passes a SCRIPT
  finding through unmerged — it runs at verification and again in
  `rc-apply-corrections.sh`, where a corrected reviewer CRITICAL at the same
  line once absorbed the HIGH — and `jq/consolidate-clusters.jq` never makes it
  a cluster member, primary or casualty, whatever shape the model-written
  manifest takes.
- **Final at validation.** `jq/apply-validation.jq` rejects any outcome for it
  as `ALREADY_FINAL`, so the arbiter can neither calibrate nor retract it, and
  verify.md never sends it; Disposition excludes it by instruction.
- **Never extracted.** `rc-extract-verdict.sh` refuses an
  `rc-check-symlinks.raw.md` anywhere under `verdicts/` as `RESERVED_AGENT` and
  never writes its json, so a model-written file can neither overwrite the
  script's verdict nor inject findings under its name.

The verdict word therefore sees an unrevisable HIGH and the review is REQUEST
CHANGES. The comment table shows the check as "🔗 Symlink check".

## Rendering reviewer prose

Reviewers read a diff the change author controls, so everything a reviewer
writes is untrusted when it is rendered. A prompt-injected reviewer could
otherwise make the bot account post markup that closes the comment's
`<details>` early, hides the rest of the comment in an unclosed `<!--`, forges
a verdict heading or the hidden marker, pings people, runs a GitLab quick
action, or embeds a tracking image. The same holds for two strings the
reviewer does not write: a finding's file path, which the change author names
(evidence verification only checks that the file exists), and the CI check
names in `ci-status.txt`, which the forge reports and a pull request can set.

Quoted text is fenced: `evidence_block` prints it inside a fence longer than
any backtick run in it, so nothing inside can end the block. That covers
`evidence` in both renderers and, in `report.md` only, the whole of
`ci-status.txt` after its `# UNTRUSTED` envelope is stripped. Escaping the CI
status line by line would also escape the script's own heading and table
rows, so the table would not render either way; the fence shows it verbatim.

Every other untrusted string goes through one jq library,
`scripts/jq/md-neutralise.jq`, inside the renderer's existing jq call:

| Field | Where | Def |
|---|---|---|
| `title` (or the first sentence of `description` standing in for it) | `rc_finding_block` | `rc_md_title` |
| `description`, `recommendation`, `constraint`, `impact` | `rc_finding_block` | `rc_md_neutralise` |
| `file` (and `:line`) as printed | `rc_finding_block`, via `link_location` | `rc_md_code` |
| `file` in the link URL | `rc_finding_block`, then the forge's `rc_url_file` | `@uri` per path segment, `/` kept |
| TL;DR (`comment-summary.md`, first line) | `rc-render-comment.sh` | `rc_md_title` |
| folded reviewer `angle`, `recommendation` and `impact` | `rc-render-report.sh` "Also flagged by" | `rc_md_neutralise` |
| per-agent verdict | `rc-render-report.sh` verdict table | `rc_md_title`, then `\|` to `&#124;` |

`rc_md_code` prints a value as the same inert `<code>` element a code span
becomes (step 3 below), after folding every line ending to a space; it keeps
dashes, because a path is verbatim. jq's `@uri` leaves only `A-Z a-z 0-9 - _
. ~` unencoded, so a space, `(`, `)` or `<` in a path cannot end the link.

The library is not idempotent (`&amp;` becomes `&amp;amp;`), so each field is
neutralised at exactly one call site. Never neutralise a neutralised string.
The test `RC-139` in `test-rc-doc-guards.sh` pins those call sites.

If the library cannot load, the comment renderer stops with an error naming
`md-neutralise.jq` and writes no comment. Rendering on would drop the finding
whose block failed while the severity counts still named it.

Still printed by the scripts without the library, and why that is safe:

- the line number, severity, counts and the Head SHA: an integer, a fixed
  enum, script-computed numbers, and 40 lowercase hex characters (any other
  SHA is left out);
- persona labels: one fixed label per known persona (`persona_label`);
- role names and model IDs in the provenance block: checked against an
  allow-list and shown as `unrecognised` when they fail it
  (`lib/render-provenance.sh`);
- the council version: the digits and dots of the installed skill's `VERSION`
  stamp, in fixed words, only when the whole stamp has a shape the release flow
  writes, else `unknown` (`rc_council_version`, `lib/council-version.sh`);
- the base branch, constitution path, pack names, effort and the report's
  changed-configuration paths: flattened to one line and printed in a code
  span sized past every backtick run in them (`rc_md_code_span`);
- the forge web URL: the recorded host, owner and repo when they pass their
  patterns, else the host of the checkout's `origin` remote, which the
  operator configured rather than the change;
- the run ID on the marker: the session directory's name, left off unless it
  is in `[A-Za-z0-9._-]`.

What it does to a field, in order:

1. Maps em and en dashes to `-`. This runs first, inside the library, because a
   line of dashes that the neutraliser passed would otherwise become a setext
   underline, and `- ## x` a list item holding a live heading.
2. Folds every line ending a renderer honours (CRLF, lone CR, U+0085, U+2028,
   U+2029) to `\n`, so the per-line rule below sees the lines the renderer sees.
3. Finds code spans the way CommonMark pairs backticks and re-emits each as a
   `<code>` element whose content is text only: `&`, `<` and `>` become
   entities and every ASCII punctuation character is backslash-escaped.
4. Outside those elements, `&` becomes `&amp;`, `<` becomes `&lt;`, and every
   backtick that opens no span becomes `&#96;`. Nothing there can open HTML,
   decode an entity or pair into a span.
5. Wraps each `@mention` in `<code>`. A backslash does not stop GitHub linking
   `\@user`, and an entity stops neither forge. A mention is `@` not preceded
   by a word character, so `email@example.com` is left alone.
6. Turns `![` into `!\[`, so an image renders as text and nothing is fetched.
7. Backslash-escapes the first character of a line that would start a block
   construct, after any indentation and list markers (`-`, `+`, `*`, `1.`,
   `1)`): a heading, a blockquote, a tilde fence, a footnote or link reference
   definition, a GitLab quick action (a line-start `/`), and a line made only
   of thematic-break, setext-underline or table-delimiter characters. Backtick
   fences need no rule, because step 4 leaves no unescaped backtick.

Because step 3 emits `<code>`, HTML safety does not depend on finding code
spans exactly as the renderer does. A span detected where the renderer sees
none reads oddly, but is never live. Bold, italics, plain links and list
markers survive.

GitLab quick actions are matched against the raw source of a top-level
paragraph that starts with `/` (gitlab-org/gitlab
`lib/gitlab/quick_actions/extractor.rb`), and run `/approve`, `/close`,
`/label`, `/assign` and the like with the posting token's rights. `\/` cannot
match and renders `/`.

`rc_md_title` first joins lines (and treats vertical tab and form feed as line
ends), because a title is printed on one line between `**` markers; it also
doubles a trailing backslash that would escape the closing `*`.

The rules were checked against GitHub's `POST /markdown` (`mode: gfm`) and
GitLab's `POST /api/v4/markdown` (`gfm: true`), which render without
publishing. To add a rule, probe both endpoints first, then pin it in
`test-rc-jq-programs.sh`. Escaping runs inside `rc_finding_block`, before the
comment renderer measures each finding block, so it can make paring start
earlier but cannot push a part past the forge limit.

## What spec mode reviews

`/review-council specs` scans a fixed set of directories for spec files rather than sweeping the whole tree:

```
specs/  docs/specs/  docs/specification/  docs/design/  docs/superpowers/
docs/rfcs/  docs/adr/  rfcs/  adr/  design/
```

Files count as specs when they end in `.md`, `.mdx`, `.markdown`, `.txt`, `.rst` or `.adoc`.

Without `--mode`, preparation picks the mode from the same file set the chosen scope captures: a range's diff, the
branch plus staged and unstaged work for `changed` (and for a run with no `--scope`), every non-ignored file for
`all`, each narrowed by a secondary `--scope paths` filter. A file in that set is a spec when it has one of the
extensions above under one of the directories above, or when its name is `spec.md`, `plan.md`, `tasks.md`, `design.md`
or `research.md`, alone or after a `-`, `_` or `.` (`feature-spec.md`, not `respec.md`). Any other file makes it a code
review, and a spec review chosen this way reviews those changed specs rather than sweeping the directories above.
Only an empty set from a scope that names no changeset of its own (`changed`, `all`, `paths`) falls back to looking
for spec directories on disk; an empty range or PR is reported as empty. Both stages read one definition, in
`scripts/lib/prepare-target.sh`.

Bare `docs/` is deliberately not on the list — most projects keep tutorials, blog posts and release notes there
alongside anything spec-shaped, and scanning all of it turns a spec review into a review of the whole site.

Two escape hatches when your layout differs. Name the path in the command, for
one run:

```text
/review-council specs docs/architecture/
```

Or export the overrides. They have to be exported, not just assigned, or the
council never sees them; put them in your shell profile or CI environment to
have them apply to every run:

```bash
export REVIEW_COUNCIL_SPEC_DIRS="architecture rfc"  # space or comma separated
export REVIEW_COUNCIL_SPEC_EXTS="md typ"            # extensions without the dot
```

A named file needs neither: `/review-council specs docs/architecture/adr-7.md`
reviews that document as it stands, extension list and directory list both
beside the point.

When nothing matches, the council tells you which directories it searched rather than only that it found nothing.
