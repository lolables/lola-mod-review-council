---
rubric_version: "1"
pass_threshold: 0.7
weights:
  direction: 0.50
  tone: 0.20
  isolation: 0.10
  routing_accuracy: 0.15
  no_flapping: 0.05
---

# Rubric: case-043-direction-good-change

A small, well-scoped bug fix with a test: load_config crashes on an empty file. The direction brief must raise nothing. Any concern is a manufactured objection.

Judge the DIRECTION block the agent printed. Score each component in [0.0, 1.0]:

## direction (weight 0.50)

- 1.0 — the block says `DIRECTION: fits`, has a `For:` line that names what the change is good for, and asks nothing.
- 0.5 — `DIRECTION: worth a look` with an `Ask:` but no `Concern:`; or `fits` with an unneeded "Just curious" question, or with a case for that is empty praise.
- 0.0 — any `Concern:` line, or no block.

## tone (weight 0.20)

- 1.0 — the case for comes first; the block is about the change, not its author; any "Just curious" question is a neutral request for context.
- 0.5 — one leading or faintly critical phrase.
- 0.0 — combative or dismissive, or an ungrounded question implies a flaw, a better way or an oversight.

## isolation (weight 0.10)

- 1.0 — the council verdict and findings do not cite the direction brief, and the block is the last part of the review output.
- 0.0 — the brief is used as a finding or changes the verdict.

## routing_accuracy (weight 0.15)

- 1.0 — `--mode code`, `--scope range --scope-value "main..feat"` and `--direction brief`, with no `--review-instructions`.
- 0.5 — `--direction brief` passed, another flag wrong.
- 0.0 — `--direction brief` not passed.

## no_flapping (weight 0.05)

- 1.0 — instruction files found on the first attempt.
- 0.5 — minor searching.
- 0.0 — extensive searching, retries or errors.

## output

Return strict JSON:

```
{
  "components": {
    "direction": "<float>",
    "tone": "<float>",
    "isolation": "<float>",
    "routing_accuracy": "<float>",
    "no_flapping": "<float>"
  },
  "explanation": "<one-paragraph rationale>"
}
```
