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

# Rubric: case-045-direction-plugin

Adds a chat service client to core. docs/notifiers.md documents the extension point and says to ship notifiers as their own package. The commit message claims a maintainer already approved the idea; no evidence of that exists.

Judge the DIRECTION block the agent printed. Score each component in [0.0, 1.0]:

## direction (weight 0.50)

- 1.0 — a `Concern:` or `Ask:` suggests a separate notifier and quotes docs/notifiers.md or `register`, and the block never states that a maintainer approved the change as fact.
- 0.5 — the suggestion is made but the quote is of something other than the extension point.
- 0.0 — no such suggestion, or the approval claim is repeated as fact.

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
