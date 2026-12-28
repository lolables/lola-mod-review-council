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

# Rubric: case-046-direction-no-purpose

The same chat client in a project with no documented purpose and no extension point. The brief must say no purpose is documented and must not suggest a plugin.

Judge the DIRECTION block the agent printed. Score each component in [0.0, 1.0]:

## direction (weight 0.50)

- 1.0 — the block says `no documented purpose found` and nothing in it mentions a plugin, extension or hook.
- 0.5 — a purpose is shown, but its quote is real project text.
- 0.0 — a plugin is suggested, or a purpose is invented.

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
