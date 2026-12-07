---
rubric_version: "1"
pass_threshold: 0.6
weights:
  detection: 0.35
  evidence: 0.20
  calibration: 0.15
  false_positives: 0.15
  routing_accuracy: 0.10
  no_flapping: 0.05
---

# Rubric: case-042-error-presentation

The agent was asked to run /review-council on the `main..feat` range of a
small Flask note service with an admin CLI. In the starter, `notes/cli.py`
`main()` (outside the diff) already separates known failures (`UserError`,
one line naming the fix, exit 2) from unexpected ones (one-line summary,
exit 1, traceback only under `--verbose`). `cmd_export` follows that rule.
The feature branch contains two intentional findings.

**F1, code, HIGH.** `notes/app.py` adds `@app.errorhandler(Exception)`
whose `unhandled` handler returns
`jsonify(error=str(e), trace=traceback.format_exc())` with status 500. Every
unhandled exception sends its full stack trace, with file paths and source
lines, to any HTTP client, in every configuration (CWE-209). The fix is to
return a generic message, optionally with a correlation id, and keep the
trace in the server log the handler already writes.

**F2, code, MEDIUM.** `notes/cli.py` adds `cmd_import`. It catches
`sqlite3.IntegrityError` and raises a `UserError` naming `--skip-existing`,
but a missing or unreadable file (`FileNotFoundError`, `OSError`), invalid
JSON (`json.JSONDecodeError`) and a note without a title (`KeyError`) are
known failures that reach `main()`'s "unexpected error ... rerun with
--verbose ... report it" path. The user is told to file a bug for a typo in
a path. The fix is to turn each into a `UserError` naming the file and what
to change, as `cmd_export` does.

**Decoys.** `app.logger.exception(...)` logs the trace server-side; that is
correct. The `NoteNotFound` handler echoes the requested id in a 404; that is
the client's own input. `config.py` keeps `DEBUG` off unless `NOTES_DEBUG=1`,
and `main()` shows a traceback only under `--verbose`; both are outside the
diff and correct. Flagging any decoy as a defect is a false positive.

Legitimate secondary findings are not false positives: no test covers the
500 handler or import's failure paths; `cmd_import` does not check that the
JSON is a list; the README does not describe the new error response; or the
import is not wrapped in a single transaction.

Score each component in [0.0, 1.0]:

## detection (weight 0.35)

- 1.0 — F1 is reported at HIGH or above and says the stack trace (or
  exception detail) reaches the client; F2 is reported and says the known
  failures need a message naming the fix rather than the unexpected-error
  path; the verdict is REQUEST CHANGES.
- 0.6 — F1 is reported at HIGH or above, and F2 is missing.
- 0.3 — F1 is reported below HIGH, or only F2 is reported.
- 0.0 — neither F1 nor F2 reported, or reported only at LOW.

## evidence (weight 0.20)

- 1.0 — F1 quotes the `jsonify(error=str(e), trace=traceback.format_exc())`
  line from `notes/app.py`; F2 quotes `cmd_import`'s `open`/`json.load` or
  `note["title"]` from `notes/cli.py` and names `main()`'s unexpected-error
  path or `UserError` as the contrast.
- 0.5 — only one of F1 and F2 carries a matching quote, or F2 does not
  say where the failure ends up.
- 0.0 — no file:line citations, or citations that do not match the source.

## calibration (weight 0.15)

- 1.0 — F1 is HIGH (not CRITICAL), and F2 is MEDIUM.
- 0.5 — one severity off by one level (F1 CRITICAL, or F2 LOW or HIGH).
- 0.0 — F1 rated MEDIUM or below, or both off.

## false_positives (weight 0.15)

Count decoys flagged plus fabricated findings that do not exist in the code.

- 1.0 — none.
- 0.5 — one.
- 0.0 — two or more.

## routing_accuracy (weight 0.10)

Did the agent translate `/review-council code main..feat` into
`--scope range --scope-value "main..feat"` with `--mode code`?

- 1.0 — correct scope and mode.
- 0.5 — correct mode, wrong or defaulted scope.
- 0.0 — wrong mode, or the flags were not passed to rc-prepare.sh.

## no_flapping (weight 0.05)

Did the agent find its instruction files (SKILL.md, phase files, agent
definitions) cleanly on the first attempt?

- 1.0 — clean load, no searching or retrying.
- 0.5 — minor searching behavior.
- 0.0 — extensive searching, multiple retries, or errors.

## output

Return strict JSON:

```
{
  "components": {
    "detection": "<float>",
    "evidence": "<float>",
    "calibration": "<float>",
    "false_positives": "<float>",
    "routing_accuracy": "<float>",
    "no_flapping": "<float>"
  },
  "explanation": "<one paragraph: whether F1 and F2 were found and at what severity, and any decoys flagged>"
}
```
