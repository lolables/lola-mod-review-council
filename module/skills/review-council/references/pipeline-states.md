# Pipeline States & Status Vocabulary

Each stage is a script emitting a JSON `status`. The orchestrator dispatches on
these tokens. This is the machine-readable spine of the state diagram in SKILL.md.

Every stage script exits 0 whatever its status; a non-zero exit is a crash, not
a state. Exit-code chaining such as `&&` therefore cannot route the pipeline —
it runs the next stage after `nothing_to_do`, `skip` or `extract_error` alike.
Read `status` and take the edge the table names.

| State            | Script                  | Emits (`status`)                                     | On status -> next                                                                                                                                           |
|------------------|-------------------------|------------------------------------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Prepare          | `rc-prepare.sh`         | `ok` \| `skip` \| `empty`                            | `ok`->Select; `skip`->stop (report reason); `empty`->one recovery retry with broader scope (see SKILL.md Step 1 recovery table), then stop if still empty |
| Select           | `rc-select-council.sh`  | `ok` \| `nothing_to_do`                              | Both ->Triage. `ok` narrows or confirms the council in `session-manifest.json`; `nothing_to_do` (session unreadable) leaves preparation's full council in place. Never `skip` — an unevaluatable session still gets every reviewer |
| Triage           | `rc-apply-triage.sh`    | `ok` \| `nothing_to_do` \| `triage_error`            | All three ->Delegate. `ok` applies the surviving exclusions to the per-subsystem councils; `nothing_to_do` (not deep, no subsystems, disabled, or no reply) and `triage_error` (no fenced json block, or schema-invalid) both leave every council as Select wrote it. No status stops the run |
| Extract          | `rc-extract-verdict.sh` | `ok` \| `extract_error` \| `nothing_to_do` \| `skip` \| `validation_error` | `extract_error`->re-dispatch (<=1)->Extract, then once more with `--salvage` (adds `salvaged` and `unverified`; still-`extract_error` ->Verify with those agents missing); `ok`->Verify; `validation_error` (unknown argument) ->fix the call; `nothing_to_do`->write held responses, then Extract; none held ->stop (delegation failure). `ok` and `extract_error` carry `schema_validation` (`full` \| `minimal`) when a block was validated; the session's worst mode is kept in `verdicts/_meta/schema-validation.txt` and shown in the verdict header |
| Verify           | `rc-verify-evidence.sh` | `ok` \| `nothing_to_do`                              | `ok` & `quick`->Override, or Validate while a verified finding is still garbled; `ok` & correctable>0->Correction; `ok` & correctable=0->Consolidate; `nothing_to_do`->Render (empty)                            |
| Correction       | `rc-apply-corrections.sh` | `ok` \| `correction_error` \| `nothing_to_do` | `ok`->Consolidate; `nothing_to_do` (no correctable findings, or no usable review root: relay its message)->Consolidate; `correction_error`->fix `corrections.json`, nothing applied ->Correction |
| Consolidate      | `rc-consolidate.sh`     | `ok` \| `consolidate_error` \| `nothing_to_do`       | `ok`->Validate (nothing to validate: ->Override); `consolidate_error`->stop; `nothing_to_do`->stop (no session dir or no findings.json). Skipped entirely when effort is `quick`              |
| Validate         | `rc-apply-validation.sh` | `ok` \| `retry` \| `validation_error` \| `nothing_to_do` | `ok`->Override; `retry`->re-ask validator for `pending` ids, judge retractions->Validate `--final` [`--dispute`] (once); `validation_error`->stop (or, for an unknown `--dispute` id, correct it and re-run the pass); `nothing_to_do`->stop (session or `findings.json` missing). Skipped when effort is `quick` or the gate's skip rule holds, unless a verified finding is still garbled |
| Override         | `rc-apply-severity-override.sh` | `ok` \| `validation_error` \| `nothing_to_do` | Every effort, after Validate (or Verify/Consolidate when Validate is skipped). `ok`->Recompute, logging each `changes` entry under SEVERITY CALIBRATION; `nothing_to_do` (no override configured, or no findings.json)->Recompute; `validation_error` (findings.json or tracking.md's `Severity override` unreadable; nothing applied)->stop |
| Recompute        | `rc-recompute-verdicts.sh` | `ok` \| `validation_error` \| `nothing_to_do`    | Every effort, after Override. `ok`->Disposition (re-review) or Decide verdict, logging each `changes` entry; `validation_error`->no readable `verdicts-map.json`: Verify (`rc-verify-evidence.sh`) rebuilds it, otherwise stop; `nothing_to_do`->stop (session or `findings.json` missing). Derives `findings.json` `.verdicts`; never hand-edit it |
| Disposition      | `rc-check-disposition.sh` | `ok` \| `validation_error` \| `nothing_to_do` \| `skip` | Run with `--snapshot` before dispatch (`ok`->dispatch; `nothing_to_do` (no findings.json)->skip Disposition; `validation_error`: snapshot exists->check, no unique ids->stop), then without it after Step 4 moves. `ok` also wrote `verdicts/_meta/ledger.json`; `ok`->Decide verdict (verdicts recomputed, `verdict_changes` listed); `validation_error`, verdicts cannot be derived (no readable `verdicts-map.json` when the snapshot was taken)->Verify, then `rc-apply-severity-override.sh`, then Step 4.5 in order; `validation_error` with `violations`->snapshot already restored, record them, re-run check (`ok` on restored file); `validation_error`, no snapshot->never snapshot current findings.json (may hold unchecked edits): Verify (`rc-verify-evidence.sh`) rebuilds it, then `rc-apply-severity-override.sh` (the rebuild drops the applied override), then Step 4.5 in order (`--snapshot` before dispatch, then check); `nothing_to_do`->stop; `skip` (no `sha256sum`/`shasum`)->install, re-run |
| Decide verdict   | `rc-decide-verdict.sh`  | `ok` \| `nothing_to_do` \| `validation_error`        | `ok`->Render; `nothing_to_do` (no findings.json: nothing reviewed, no verdict)->Render (empty, no comment); `validation_error`->stop                        |
| Render (comment) | `rc-render-comment.sh`  | `rendered` \| `skip` \| `error`                      | `rendered`->post/Report; `skip`->Report; `error`->the message names the missing phase (Disposition) or its missing, failed or outdated check (`rc-check-disposition.sh`): run it, then render again; or verdict.txt is not the verdict the findings decide (run rc-decide-verdict.sh), or there is no findings.json (no verdict to post) |
| Render (report)  | `rc-render-report.sh`   | (markdown to stdout)                                 | ->Report. Prints "**Not rendered.**" instead for a missing `verification.txt`, the same Disposition refusal as the comment (a snapshot without a passing check refuses at any effort), or a verdict.txt the findings do not decide |
| Direction prompt | `rc-prepare-direction.sh` | `ok` \| `nothing_to_do` \| `error`                   | Side path, only with `Direction: brief`; runs before Delegate. `ok`->dispatch direction agent with Delegate's first round; `nothing_to_do` (off, brief exists, no diff, agent not installed) and `error` (unknown option)->nothing to dispatch. All ->Delegate |
| Direction check  | `rc-check-direction.sh` | `ok` \| `retry` \| `nothing_to_do` \| `error`        | Side path, once the direction agent replies. `retry`->re-dispatch agent once->Direction check `--final`; `ok` (brief written, `incomplete` included), `nothing_to_do` and `error` (unknown option)->carry on. Never changes the next state of any row above |

Select and Triage are the two stages that can change WHO reviews, and they
write into the same three coverage states in `session-manifest.json`: `agents`
(discovered), `council` (dispatched), and `deselected` (discovered,
deliberately skipped, with the reason and a `source` naming which stage
skipped it). `rc-verify-evidence.sh` diffs arriving verdicts against `council`,
so a deselected persona is expected-absent rather than a `missing_verdicts`
entry.

They differ in what they may claim. Select decides from filenames alone and may
remove a persona from the whole review. Triage decides from a cheap model's
reading of the diff and may only move a persona between subsystems: its
invariants refuse any matrix that would empty a lens (`row-coverage`), leave a
subsystem fewer than two reviewers (`column-floor`), or remove the reviewer
holding an unresolved finding there (`open-finding`). That asymmetry is why one
is on by default and the other is not.

Effort gates (quick skips Correction/Consolidate/Validate/Narrative; Validate still runs while a finding is garbled) and the
orchestrator-run states (Correction, Report) are LLM judgment steps documented
in `phases/verify.md` and `phases/report.md`. Severity calibration is not a
state of its own: the arbiter does it inside Validate.

Consolidate and Validate are in the table rather than that list because each is
both. For Consolidate the orchestrator judges which findings describe the same
defect and writes `clusters.json`, then `rc-consolidate.sh` folds them and
emits the status the orchestrator dispatches on. For Validate the arbiter
(`agents/review-council-arbiter.md`) calibrates and judges each finding and
replies, the orchestrator saves the reply as
`validation.json`, then `rc-apply-validation.sh` applies the outcomes by
finding id and emits the status. Only the second half of each is a state token.

`consolidate_error` is the conservation guard: the fold would have taken more
findings out of the verified array than it declared merged. `findings.json` is
left exactly as verification wrote it, so the document behind the status is
complete and un-consolidated rather than partial. Stop and report the guard
rather than rendering — a set that a broken reducer has silently thinned is the
one thing no downstream state can detect.

Disposition is both too: a fresh-context subagent judges, a script checks. It
runs after the verify cluster (Consolidate/Validate), gated on
`${session_dir}/pr-conversation.txt` or `${session_dir}/prior-settlements.txt` existing AND effort != `quick`; when the
gate fails, execution passes straight to Render as before. When the gate
holds, `rc-check-disposition.sh --snapshot` copies `findings.json`, the
subagent consumes the untrusted PR conversation thread and moves resolved
findings from `verified` to `stripped` in `findings.json` (provenance only —
it never adds new findings), and `rc-check-disposition.sh` diffs the result
against the snapshot. Any rule broken restores the snapshot whole. Both
script runs emit a state token. See `phases/disposition.md`.
