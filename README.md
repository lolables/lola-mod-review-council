# ![Review Council](docs/assets/banner.svg)

Instead of one AI reviewer catching what it can, five specialized agents review your code in parallel — security,
testing, operations, governance, and documentation — then produce a unified verdict.

A multi-persona code and specification review [harness](https://martinfowler.com/articles/harness-engineering.html) for
AI coding tools. Installs as a [Lola](https://github.com/LobsterTrap/lola) module and works with Claude Code, Cursor,
Gemini CLI, and OpenCode.

<!-- DEMO: add a hero demo showing the council running.
     Record: /review-council on a branch with known flaws — let it run through
             mode detection, the five reviewers dispatching in parallel, evidence
             verification stripping a fabricated finding, and the final verdict.
             Cut the multi-minute wait between dispatch and verdict.
     Viewer sees: reviewers announced by name, a finding visibly stripped for
             unverifiable evidence, then the unified verdict table ending in
             REQUEST CHANGES.
     Format: asciinema + svg-term-cli, or VHS (https://github.com/charmbracelet/vhs).
     Place the rendered .gif/.svg/.cast here and link it above. -->

## Review Council as a Harness

Review Council is a **harness** — the infrastructure around AI agents that guides their behavior and validates their
output. Following [harness engineering principles](https://martinfowler.com/articles/harness-engineering.html), it
combines feedforward and feedback controls to increase the probability of correct initial results and enable
self-correction:

**Guides (feedforward controls)** — anticipatory controls that steer reviewer behavior before action:
- Convention packs defining coding and documentation standards
- Reviewer protocol specifying evidence discipline and output format
- Project governance documents (Constitution extension point)
- Prior learnings from previous review runs (Knowledge tool extension point)

**Sensors (feedback controls)** — observational controls that enable self-correction after action:
- Self-attestation verification against the changeset
- Evidence checking to confirm quoted code exists in cited files
- Correction round for fixable errors (hallucinations, stale evidence)
- Quality gates (CI checks, build/test/lint results)
- Deduplication to strip redundant findings

Both control types operate computationally (deterministic CI checks, evidence verification) and inferentially (semantic
analysis by specialized reviewer agents).

## What It Does

Review Council runs a panel of specialized reviewer agents against your code or specifications:

| Persona           | Agent files                                       | Focus                                             | Temperature |
|-------------------|---------------------------------------------------|---------------------------------------------------|-------------|
| **The Guard**     | `divisor-guard-code.md`, `divisor-guard-spec.md`         | Intent drift, governance, zero-waste              | 0.1         |
| **The Adversary** | `divisor-adversary-code.md`, `divisor-adversary-spec.md` | Security, resilience, secrets, CVEs               | 0.1         |
| **The Tester**    | `divisor-testing-code.md`, `divisor-testing-spec.md`     | Test quality, coverage, isolation, economy (code) | 0.1         |
| **The Operator**  | `divisor-sre-code.md`, `divisor-sre-spec.md`             | Operations, deployment, dependencies              | 0.1         |
| **The Curator**   | `divisor-curator-code.md`, `divisor-curator-spec.md`     | Documentation gaps, content triage                | 0.2         |

Each persona ships as two agent files — a `-code` variant for code review and a `-spec` variant for spec review — so
ten files install but only five personas run per review. (`divisor` is the historical prefix the agent files carry;
it has no meaning beyond namespacing them.) Temperature is guidance the council passes to the host, not agent
frontmatter: hosts that expose no temperature control simply ignore it.

An eleventh agent file, `review-council-arbiter.md`, is not a reviewer. Once the reviewers' findings are verified and
merged, the arbiter makes one pass over the survivors: it calibrates each finding's severity against the severity pack,
then checks what the evidence check cannot — that the identifiers exist, that the evidence supports the conclusion, and
that the severity fits. Every severity change it makes is recorded with its reason. It also repairs or drops a finding
whose text came back garbled. The council asks the reviewer to resend first; if the text is still unreadable, the
arbiter runs even in a quick review, so it is not published. A high or critical finding is never dropped for this: it
still blocks, with a note that its explanation could not be read. Its name sits outside the
`divisor-*` prefix so reviewer discovery never dispatches it as a persona. If your AI tool cannot dispatch an agent by
name, the council inlines the arbiter's file into a generic subagent instead.

A twelfth, `review-council-direction.md`, is not a reviewer either. It runs only when you ask for a
[direction brief](#is-this-a-good-idea).

Each reviewer agent reviews independently and returns a verdict. The council verifies every finding against actual file
content — stripping fabricated evidence — then produces a unified result: **APPROVE** or **REQUEST CHANGES**.

Code reviewers are handed the full text of the changed files in their round, not only the diff, so reading around a
change costs them nothing. A code reviewer that approves with no findings must quote a line of one of those files from
outside the diff, or it is asked once to look again; the check is skipped when no such line exists, such as for a
change that only adds new files.

A HIGH or CRITICAL finding blocks the merge, so it has to say what goes wrong. Each one carries an **Impact** line
naming who is affected and how if the change merges as-is, printed under its recommendation in the report and the PR
comment; a reviewer that leaves it out is asked once to add it. At `standard` and `deep` effort, the arbiter lowers to
MEDIUM a HIGH whose impact only restates its category ("scope creep", "tech debt"). Scope creep stays HIGH only when it
adds trust surface, commits a contract users or downstream code will build on, or goes unmentioned in the PR/MR
description; with no description supplied, that last test does not apply.

## Model Performance

Review Council has been evaluated across Claude model tiers and AI coding tools using a suite of six test cases
covering security flaws (Go), architecture issues (TypeScript/React), multi-concern codebases (Python), false-positive
resistance (clean Go), per-persona coverage (Python), and convention pack detection (TypeScript). Each case has a rubric
with weighted dimensions and a pass threshold.

**The numbers below come from the last run of the full two-CLI matrix** — 30
cells, 6 cases x 5 CLI/model combinations — and the same data, averaged across
the two CLIs, is what `references/model-guidance.md` ships (last updated
2026-06-30). `.lola-eval/config.yaml` now pins a **single cell**,
`claude-code` + `claude-sonnet-4-6`: the `opencode` leg is commented out, as
are the Opus and Haiku rows.

Two caveats on reading the table:

- **The Sonnet rows still describe the model that runs today.** Every scored
  row in `.lola-eval/ledger.jsonl` was measured on `claude-sonnet-4-6`, and its
  recorded cost per review — $2.15 on Claude Code, $1.41 on OpenCode — matches
  the Cost/Review column below. What no longer runs on each pass is the
  OpenCode leg, not the model.
- **The Opus rows have no local provenance.** `ledger.jsonl` contains no Opus
  rows at all, so those two lines cannot be reproduced from anything in this
  repository. Treat them as unverified until someone re-measures.

Model names are given as **classes** — the values `REVIEW_COUNCIL_MODEL_CLASS`
accepts — not as specific model versions.

Averages across all six cases, per CLI/model cell:

| Model class | CLI         | Avg Score | Cases Passed | Cost/Review |
|-------------|-------------|-----------|--------------|-------------|
| Sonnet      | OpenCode    | **0.94**  | 6/6          | ~$1.30      |
| Sonnet      | Claude Code | 0.90      | 6/6          | ~$2.20      |
| Opus        | Claude Code | 0.89      | 6/6          | ~$5.35      |
| Opus        | OpenCode    | 0.88      | 6/6          | ~$2.50      |
| Haiku       | Claude Code | 0.72      | 4/6          | ~$0.34      |

**Sonnet-class is the recommended model.** It achieves the highest average score across all test cases, passes every
case on both CLIs, and costs roughly half of what Opus does per review. Opus matches Sonnet on detection quality but
does not meaningfully outperform it on any dimension while costing 2-4x more.

Haiku passes four of six cases but falls below the pass threshold on Go clean code (0.40) and TS convention pack (0.45).
It is suitable for quick scans where cost matters more than precision.

**Run the arbiter on the largest model class you have**, at least as capable as the reviewers. It is one dispatch per
review against five or more reviewer dispatches, so it is the cheapest place to spend on a bigger model, and it is where
severity is decided. The clean-code row below is the reason: the one case that measures restraint is where the smallest
model fell short (0.40). The composite does not record which component cost those points, so read this as a direction,
not a measurement. The module names no model and sets none: pin the arbiter's model through your AI tool's own agent
configuration. Where the tool offers no such setting, the arbiter runs on the same default model as everything else.

Per-case scores, **one column per CLI/model cell** — `CC` is Claude Code, `OC` is OpenCode. The per-case table in
`references/model-guidance.md` reports the same run **averaged across both CLIs**, so its figures are the row-wise
means of the pairs below, not different measurements:

| Case                              | CC/Opus | CC/Sonnet | CC/Haiku | OC/Opus | OC/Sonnet |
|-----------------------------------|---------|-----------|----------|---------|-----------|
| Go security (4 flaws)             | 1.00    | 1.00      | 0.85     | 1.00    | 1.00      |
| TS/React architecture (5 flaws)   | 0.73    | 0.73      | 0.73     | 0.73    | **1.00**  |
| Python multi-concern (7 flaws)    | 0.88    | 1.00      | 1.00     | 0.88    | 1.00      |
| Go clean code (0 flaws)           | 1.00    | 1.00      | 0.40     | 1.00    | 1.00      |
| Python per-persona (6 flaws)      | 1.00    | 0.84      | 0.90     | 0.90    | 0.84      |
| TS convention pack (5 violations) | 0.75    | 0.85      | 0.45     | 0.79    | 0.79      |

The eval harness lives in `.lola-eval/` and uses `lola-eval` with custom providers and a trajectory judge. Run
`task lola-eval:test` to reproduce — it installs the harness into `.venv` on first use, which needs
[`uv`](https://docs.astral.sh/uv/). Reproducing the scores also needs `promptfoo`, `bubblewrap` and the `lola` CLI,
which installs the module into each eval cell; every `task lola-eval:*` target that runs evals checks for them
and prints how to install any that are missing.

## Install

### Prerequisites

Throughout this README, **forge** means the code-hosting platform a repository
lives on — GitHub or GitLab. Anything described as going "through the forge" is
a `gh` or `git` call to that platform, not something the council does locally.

**1. Bash 4+ and [`jq`](https://jqlang.github.io/jq/) — always.**

Every script needs both. If either is missing the scripts report it and skip
rather than misbehave.

**2. GNU `timeout`, from coreutils — if you review pull requests.**

Only the three scripts that call a forge use it — session preparation, target
cloning and comment posting — where it bounds every call so a hung `gh` or
`git` cannot stall a review. The rest of the pipeline, evidence verification
and report rendering included, runs without it. Skip it only if you never
leave the local-diff path.

**3. On macOS, expect all three to be missing.**

Its Bash is 3.2, and it has no `timeout` at all. Homebrew installs GNU tools
under a `g` prefix, so `coreutils` provides `gtimeout` — the scripts accept
either name, and no `PATH` changes are needed.

```bash
brew install bash jq coreutils uv  # macOS
sudo apt-get install jq coreutils  # Debian/Ubuntu
sudo dnf install jq coreutils      # Fedora/RHEL
```

**4. The `lola` CLI — for the recommended install path only.**

`lola mod add` and `lola install` below are that tool. It is not packaged with
this module; install it from [the lola project](https://github.com/LobsterTrap/lola).
The manual install path needs nothing but `git` and `cp`.

**5. [`uv`](https://docs.astral.sh/uv/) — only to reproduce the eval scores.**

No part of a review touches it. It appears in the macOS line above because
`task lola-eval:*` builds the eval harness's virtualenv with it, and keeping
one list means a laptop and the CI leg install the same set. Installing the
module through lola, skip it. On Linux there is no distribution package:

```bash
curl -LsSf https://astral.sh/uv/install.sh | sh
```

**6. [`task`](https://taskfile.dev) — only if you clone this repository.**

Every check, test and eval target in this repo runs through it (`task check`,
`task test`, `task lola-eval:test`). Users installing the module never need it.
Install it per [the go-task instructions](https://taskfile.dev/installation/).

### Via Lola (recommended)

```bash
lola mod add https://github.com/lolables/lola-mod-review-council.git -n review-council
lola install review-council -a claude-code -s user
```

`-n review-council` is required: without it lola registers the module under the
name `lola-mod-review-council`, and `lola install review-council` fails with
`Module 'review-council' not found`. `-a` names your AI tool (`lola install --help`
lists the others) and `-s user` installs for every project; omit either and lola
prompts for it.

### Manual

Clone and copy the module directory into your project's AI tool configuration. The paths below are Claude Code's; if
you use another tool, substitute its config directory (`.cursor/`, `.gemini/`, etc.) for `.claude/` throughout
**before** you run step 2.

1. Clone the module outside your project — the remaining steps run from your project root, so the clone is referred
   to by absolute path:

   ```bash
   git clone https://github.com/lolables/lola-mod-review-council.git /tmp/review-council
   ```

2. From your project root, create the agent and skill directories:

   ```bash
   mkdir -p .claude/agents .claude/skills
   ```

3. Copy the agent files — the reviewers, the arbiter and the direction agent:

   ```bash
   cp /tmp/review-council/module/agents/*.md .claude/agents/
   ```

4. Copy the skill directory:

   ```bash
   cp -r /tmp/review-council/module/skills/review-council/ .claude/skills/review-council/
   ```

5. Optional — copy the maintainer diagnostic skill. `review-council-debug`
   exercises the review-council scripts against the current repository and
   judges whether their output is clear enough for an orchestrator to act on.
   Nothing in a review calls it; skip it unless you are debugging the module
   itself:

   ```bash
   cp -r /tmp/review-council/module/skills/review-council-debug/ .claude/skills/review-council-debug/
   ```

The convention packs ship in the skill's `references/` directory, so step 4 installs them — including
`reviewer-protocol.md`, which every reviewer agent depends on. To override a shipped pack or add your own, see
Customization under Convention Packs.

### Optional Dependency: `gh` CLI

The Curator agent can file GitHub issues for documentation gaps when a Docs repo is configured (see Extension Points).
This requires the [GitHub CLI](https://cli.github.com/) (`gh`) to be installed and authenticated (`gh auth login`).
Without `gh`, the Curator reports gaps as review findings instead.

## Quick Start

```
/review-council              # auto-detect from current branch
/review-council code         # force code review mode
/review-council specs        # force spec review mode
/review-council 42           # review PR #42
/review-council main..feat   # review a ref range
/review-council HEAD         # review only the latest commit
/review-council src/auth.go  # review named files, tracked or not
/review-council deep 42      # review PR #42 at the deep effort tier
/review-council 42 -> focus on error handling   # tell the reviewers what to look at
```

Whatever follows `->` is a review instruction, and every reviewer gets it as you
wrote it. Put `quick`, `deep` or a request to post before the `->`: after it, they
are part of the instruction. It can point them at an area or rule a topic out, but it cannot change
the evidence or severity rules. The verdict says that instructions were given,
not what they were. Reviewers are told not to repeat them in a finding, but that
is an instruction to a model, so do not put secrets in them. For a batch run, see
[Adding run-specific guidance](docs/batch-reviewing-prs.md#adding-run-specific-guidance).

Naming a file reviews that file whatever git makes of it — untracked, ignored,
or committed and unmodified. Naming a directory keeps its other meaning: it
filters the changeset to what changed under it, rather than sweeping the tree.

Outside a git repository, naming files or directories still works: a file is
reviewed whole and a directory as every file under it, and the council warns
that there is no diff, base branch, or forge context behind the review. With no
`.gitignore` to consult, files a directory walk finds that look like
credentials (`.env`, `*.pem`, `*.key`, SSH private keys and the like) are left
out and counted in that warning; name one explicitly to review it. Anything
that compares history (the current branch, a ref range, a PR number), and
`--base`, needs a repository and says so.

Whatever you name must sit inside the directory you run the review from:
findings are checked against that directory, so a target reached through `..`,
an absolute path, or a symlink leading elsewhere is refused rather than
reviewed and then silently emptied. `cd` to a directory that contains it.

A PR number is looked up on the host of the checkout's `origin`: github.com,
gitlab.com, or any self-hosted GitLab `glab` is logged in to. If `origin` uses a
different hostname from the web address, such as an SSH alias, give the full URL
instead. A port in an `ssh://` origin is fine. If the web address has a port, log
in with `glab auth login --hostname <host> --api-host <host>:<port>`. If `origin`
itself is an `https://` address with a port, also give the full URL, without the
port, instead of the number.

An agent starting the review mid-session should pass the target as the skill's
arguments, as above. Without arguments, the council takes its target from the
request in the conversation, and falls back to the defaults only when that
request names none.

### Effort tiers

An **effort tier** sets how much work a review is allowed to do. Say the word
anywhere in the command; leave it out and you get `standard`.

| Tier       | What it does                                                                        |
|------------|-------------------------------------------------------------------------------------|
| `quick`    | One pass over the whole changeset. Skips the correction round, consolidation, the narrative and, unless a finding's text is unreadable, severity calibration; never offers to iterate |
| `standard` | The default. Full verification and report; up to 3 fix-and-re-review iterations      |
| `deep`     | Splits the changeset into subsystems and dispatches reviewers per subsystem, after pricing the fan-out; up to 5 iterations |

Deep is the only tier that runs Decompose, Subsystem Triage and the Cost
Estimate. What each of those does is in [the pipeline
reference](docs/dev/pipeline.md).

The full list of input forms — directory paths, URLs, ref ranges, effort words,
review instructions, and the post-the-result phrasings — is the decision table
under "Step 0: INTERPRET INPUT" in
[the skill itself](module/skills/review-council/SKILL.md) (installed as
`.claude/skills/review-council/SKILL.md`). This is the module's own file, not
the `AGENTS.md` in your project that Extension Points asks you to edit.

### Is this a good idea?

The council reviews whether a change is well made. To also ask whether it should be made, add `--direction brief`, or
just ask:

```
/review-council 42 --direction brief
/review-council is this a good idea?
```

One extra agent weighs the change against the project's documented purpose, what it would cost to maintain, and whether
it belongs in core, a plugin or something you already have. The result is printed at the very end of the run and added
to `report.md`:

```
DIRECTION: worth a look
Purpose:  Send build events to people who care about them.
          README.md: "A small notifier for build events."
For:      Teams that live in chat would see failures sooner.
Concern:  Adds a second notification path to maintain.
          docs/hooks.md: "Notifiers receive every event through the hook."
Ask:      Could this use the existing notifier hook?
          docs/hooks.md: "Notifiers receive every event through the hook."
```

- **It is private.** It never appears in the PR comment, and it never changes the verdict or skips a reviewer.
- **It must show its source.** A script checks each quote and drops anything it cannot find, and says how many it
  dropped. Quotes about the project must predate the change, so a PR cannot edit the README and be judged by its own
  edit. A real quote does not prove the point made from it: that judgment is yours.
- **"Nothing to raise about the idea itself" is a normal answer.** It can sit beside REQUEST CHANGES: a good idea may
  still have bugs. At most one question may have no source. It is labelled "Just curious".
- **"Incomplete" means it could not tell.** You see it when the agent gave no usable answer, or when the PR could not be
  checked out and nothing in the change alone stood out: the project's own docs and code were never read. It also
  appears when points were raised but no base commit could be found to check their quotes against.
- It needs a change to judge, so it is skipped for a whole-project code review. Spec reviews always qualify.

It is off by default and costs one more agent per review. For a whole queue, see
[Batch reviewing PRs](docs/batch-reviewing-prs.md#asking-whether-each-pr-is-a-good-idea).

### Posting the verdict to a PR

The hidden marker the council embeds in its comment is one artifact doing three
jobs on the next run — it locates the comment to edit, bounds which replies
count as new, and tells a batch run this PR was already reviewed:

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
sequenceDiagram
    participant You
    participant Council
    participant PR as GitHub PR

    Note over Council,PR: First review
    Council->>Council: render comment body
    Council->>You: show body and ask to send
    You-->>Council: approve
    Council->>PR: post comment with hidden marker

    Note over Council,PR: Re-review of the same PR
    Council->>PR: find comment by marker
    PR-->>Council: prior verdict and its timestamp
    Council->>PR: fetch replies since the previous run read the thread
    PR-->>Council: pr-conversation.txt for Disposition
    PR-->>Council: earlier settlements from the verdict's hidden ledger
    Council->>You: show updated body and ask again
    You-->>Council: approve
    alt same commit, no replies
        Council->>PR: edit the same comment in place
    else new commit, or replies to answer
        Council->>PR: post a new comment, mark the old one Obsolete
    end
```

For PR/URL reviews you can ask the council to post its verdict back to the PR
("review PR 42 and post the result"). Posting is **opt-in and PR-only**. The
council renders a human-first summary comment — verdict, TL;DR, severity and
per-agent tables, findings in collapsible sections — and **shows it to you and
asks before sending** (say "post without asking" to skip the prompt). Ask for the
post in the same request as the review: a review that was not asked to post
refuses to, so asking afterwards means running the review again with the post
request. A re-review of the same commit with nothing new said edits the
existing comment (matched by a hidden marker), or leaves it alone when nothing
changed. A re-review of a new commit, or one that read replies, posts a new
comment and marks the old one **Obsolete**, so the answer arrives with a
notification instead of as a silent edit.

A **This run** line under the counts says when the run started (UTC), whether
the head moved since the previous verdict, and, on a re-review, what it read:
"no new replies", or how many replies and how many edited earlier comments,
and what they changed. Only counts that are not zero appear: resolved (a reply
showed the finding fixed), "LOW deferred at a reply's request" (a LOW finding
left out because a reply asked to defer it), and "kept despite a reply" (a reply
argued with the finding or said it was fixed, and the source did not bear that
out). A re-review retires only verdicts its own account posted; when another
account's verdict is still shown (a changed token, or CI and a maintainer
posting as different accounts), the line says so without naming the account.

**The verdict header says how the review ran.** Under the verdict and the
automated-review banner, the comment and `report.md` carry the same provenance
block, written by scripts rather than by the model:

- **Reviewed**: the base commit the diff was taken against and its branch, the
  head commit, and the effort tier. For a pull request the base is the
  merge-base the forge diffed against, as GitHub or GitLab reports it. Without
  a base (`--scope all`, or a forge that could not report one) the line names
  only the head.
- **Rules**: the constitution and the project packs the review ran under, or
  `none`.
- **Instructions**: "additional instructions were provided", when you gave
  review instructions (see [Quick Start](#quick-start)). The line never says what
  they were, and without any it is left out.
- **Council version**: the installed council that ran the review: `vX.Y.Z` for
  an install from a release, `unreleased, after vX.Y.Z` (or `unreleased, before
  the first release`) for an install from `main`, and `unknown` when the
  skill's `VERSION` stamp is missing or in no shape the release flow writes.
  An install older than a fix shows a lower version, so a stale install is
  visible from the report alone.
- **Verdict format check**: `full` when reviewer verdicts were checked by the
  `jsonschema` validator, `minimal` when the jq fallback ran because it was
  missing or incompatible. The session keeps the worst mode any extraction used.
- **Models**: for each reviewer, the coordinator and the validator (the arbiter), the model
  that was *requested* (`host default` unless the orchestrator named one at
  dispatch) and the model the agent *reported* about itself. A reported ID is
  the agent's own claim, not a confirmation from the host; "not reported"
  means it made none.
- **Coverage gap**: every dispatched reviewer that returned no verdict, by
  name. A missing verdict caps an APPROVE at APPROVE WITH ADVISORIES, and the
  comment's reviewer table gives that reviewer a `❌ No verdict` row.

An ID or name that is not a plain identifier is shown as `unrecognised` rather
than printed; a branch name, constitution path or pack name is shown inside a
code span nothing in it can close.

**Reviewer text is displayed, not executed.** Reviewers read the change under
review, so the council treats what they write as untrusted when it renders the
comment and `report.md`. In finding text, `@name` mentions appear as code and
notify nobody, image embeds and raw HTML appear as plain text, and a line that
would start a heading, quote, table, code block or GitLab quick action appears
literally. Bold, italics, inline code and links still render. A finding's
file path, which the change's author chooses, is shown as inert code that still
links to the file, and `report.md` shows the forge's CI check names as a
verbatim code block.

GitHub is supported via `gh` and GitLab via `glab` (merge request notes, on
gitlab.com or any self-hosted host `glab` is logged in to). When the CLI is
absent or the forge is neither, the comment body is rendered to a file and you
post it manually — nothing is sent silently. GitLab cannot hide a note, so a
superseded GitLab verdict keeps an "Obsolete" banner and folds the rest of the
note into a collapsed `<details>` block.

On a re-review, that same marker also tells Prepare where the council's prior
verdict landed: it fetches what was said since the previous run read the thread
so the Disposition step (below) can triage maintainer follow-up against the
surviving findings. On GitHub that is issue comments, review bodies and inline
review comments, plus earlier comments edited since; comments from bot accounts
and other council verdicts are left out. Only the council's own accounts count
as the council: the account the review runs as, the `@user` owners in the base
branch's CODEOWNERS, and any `Council accounts:` you configure. A comment that
looks like a council verdict from anyone else is ignored. Replies are scrubbed before the models
read them, following how markdown is parsed (CommonMark, the same rules on
GitHub and GitLab) rather than a list of tags, and removing more when unsure.
Removed: HTML comments; every well-formed HTML tag with its attributes (its text
stays); `script`, `style`, `template`, `noscript`, `svg` and `math` with their
content; CDATA, processing instructions and declarations; images (replaced by
`[image: alt]`); link titles; link reference definitions; `data:` URIs;
and invisible Unicode, including tag characters and variation selectors. An
unclosed script, style or raw-HTML construct hides the rest of the reply. Kept
verbatim: a fenced code block opened at column 0, and a code span on one line
when every backtick in its paragraph pairs on that line (otherwise the paragraph
is scrubbed like text). So text the forge itself reads as a tag goes too:
`List<String>` outside code becomes `List`. CSS-hidden text and text inside
attribute-hidden elements are not detectable without rendering and stay.

What reaches the models is also bounded, in bytes after indentation: a reply
keeps its start and end up to 8 KB, a review body 4 KB and an inline comment
2 KB, each saying how much was cut (a coarse pre-cut bounds what is scrubbed,
and drops the tail when the cut part could change markup state). Each file has a
budget (`pr-conversation.txt` 64 KB, each section of `prior-reviews.txt`
32 KB) shared equally among authors, newest first within an author, so one
account cannot push out another's reply. The PR comment's "This run" line says
how many replies were left out for size. Enough accounts each posting at the cap
(about thirty against a 3 KB reply) can still crowd out a reply. A deferral (a LOW finding someone asked not to address yet) and a claim the council checked and kept are carried forward in a hidden ledger in the council's own verdict comment, shown as a collapsed "Settled earlier" list. A deferral holds until a later reply revokes it or the finding is raised above LOW, and a kept claim is checked again against the code on every run except at `quick` effort, which carries the list unchanged. At `quick` effort a deferred LOW finding is therefore listed both as a finding and under "Settled earlier". The list holds up to 20 settlements (fewer if they pass 4 KB), dropping the earliest first. Collaborators who can edit comments can edit the ledger, so it is weighed like a reply: it can hold back a LOW finding, never a HIGH or CRITICAL one. An edited review
body is not re-read. On GitLab those replies are the merge request's notes,
and an edited note is not re-read; GitLab approvals and review threads are not
imported. The reviewers themselves are shown none of this, nor any existing
review or comment by anyone else, so that their findings stay independent; they
do see the pull request's description, linked issues and CI status. See [the pipeline
reference](docs/dev/pipeline.md) for what Disposition does with that
conversation.

### Reviewing PRs you haven't checked out

When you review a GitHub PR or GitLab merge request by number or URL and are
not already on that branch, the council materializes the PR head into a
per-repo cache under `$XDG_CACHE_HOME/review-council/clones/` so reviewers read
real files instead of only the diff. Your working tree is never touched. The
cache keeps the newest `REVIEW_COUNCIL_CLONE_CACHE_MAX` (default 10)
repositories. Each review reads a tree of its own under `clones/.runs/`; those
trees, from both forges together, are kept for up to six hours and only the
newest `REVIEW_COUNCIL_MAX_RUN_TREES` (default 8; `0` keeps only the current
review's tree). Re-run a review rather than resuming one older than that.

- **GitHub:** a blobless partial clone, with a shallow fallback. Cloning never
  prompts for credentials: a private repository needs `gh` (github.com) or a
  configured git credential helper. The clone is shared, but each review checks
  the pull request's head out into a tree of its own under `clones/.runs/`, as
  GitLab's reviews do, so concurrent reviews of one repository do not disturb
  each other. A github.com repository larger than
  `REVIEW_COUNCIL_CLONE_MAX_BYTES` (default 2 GiB, by the size GitHub reports)
  is not cloned, and the review falls back to the diff (see below); when GitHub
  cannot say, or the host is not github.com, the clone goes ahead. A pull
  request whose files would take more than `REVIEW_COUNCIL_CHECKOUT_MAX_BYTES`
  (default 2 GiB) once checked out is not cloned either. That size is asked of
  GitHub before the clone, and the review falls back to the diff when GitHub
  cannot say, as for a tree of very many files; on other hosts it is not
  checked. A pull request you have checked out yourself (`gh pr checkout`) is
  reviewed in place, with no clone and none of these limits. Files are checked out exactly as
  committed: Git LFS files appear as their pointers, and `.gitattributes` line
  ending or encoding conversions are not applied.
  Committed symbolic links are written as plain files holding their target
  text, so no reviewer reads through one; if a live link survives anyway, the
  review falls back to the diff. Your own checkout is not reviewed in place
  when it tracks a link leading out of the repository: the cached copy is
  reviewed instead.
- **GitLab:** the repository archive at the merge request's head commit,
  downloaded through `glab` with the credentials glab holds for that host, so a
  private project works wherever `glab auth login` has been run. Every file the
  merge request changes is then fetched exactly, so `.gitattributes` cannot hide
  or rewrite it. Archives naming paths outside their own tree are refused, and
  every symbolic link, hard link and special file in the extracted tree is
  deleted so no reviewer reads a file outside it; a finding on a file the merge
  request commits as a symlink therefore cannot be verified. The cache keeps
  the archive; each review unpacks a copy of its own under `clones/.runs/`, so
  concurrent reviews of one project do not disturb each other. Oversized
  archives fall back to the diff: the caps are `REVIEW_COUNCIL_ARCHIVE_MAX_BYTES`
  (default 200 MiB), `REVIEW_COUNCIL_ARCHIVE_MAX_UNPACKED_BYTES` (2 GiB),
  `REVIEW_COUNCIL_ARCHIVE_MAX_ENTRIES` (200000) and
  `REVIEW_COUNCIL_MAX_CHANGED_FILES` (500). A cap of `0` is accepted:
  `REVIEW_COUNCIL_MAX_CHANGED_FILES=0` makes every merge request fall back to
  diff-only review.

When a pull request is reviewed from its diff alone, the review says so and
why. When a cap was the reason, it names the variable and the value to set
before re-running, for example
`REVIEW_COUNCIL_CLONE_MAX_BYTES=4294967296`.

Whatever the forge, a change that adds or retargets a symlink leading out of
the repository gets a HIGH finding from the built-in symlink check, shown as
"🔗 Symlink check", whatever the reviewers conclude. Renames and chains through
other links in the pull request's tree are judged too; when the forge cannot
list that tree whole (more than `REVIEW_COUNCIL_MAX_HEAD_LINKS` links, default
500), the check judges the diff alone and says so in its output.

When materialization fails, the review falls back to the diff alone: built by
git if the directory you started in already holds the pull request's commits,
otherwise the one the forge serves.
GitHub serves none for a pull request changing more than 300 files, so the
review then stops, says nothing was reviewed, and gives both reasons. If the
clone was refused by a cap, raise the variable the message names and re-run: a
diff taken from a clone has no such limit. The exception is the shallow fallback
clone, which may lack the history a diff needs and then still depends on
GitHub's; the message then names the cached clone to delete before re-running.

A pull request whose diff is larger than `REVIEW_COUNCIL_DIFF_MAX_BYTES`
(default 50 MiB) is not reviewed at all, rather than reviewed from part of it.
The message names the variable to raise.

### Reviewing a whole repository at once

`scripts/review-open-prs.sh` points the council at every open PR in a repository
rather than one at a time — classifying each PR's effort tier, skipping ones
already reviewed at their current head, and dropping dependency-bot PRs before
they cost anything. It is an operator tool you run from a clone of this
repository; the module does not ship it. It reviews GitLab merge requests too,
through `glab`, on gitlab.com or any self-hosted host `glab` is logged in to:

```bash
./scripts/review-open-prs.sh https://gitlab.example.org/group/sub/project/-/merge_requests/7
```

See **[Batch-reviewing every open PR](docs/batch-reviewing-prs.md)** for the
queue-admission rules, the tuning variables, the confirmation prompt, and how to
watch a run.

## How It Works

The `/review-council` command is a re-entrant state machine,
implemented as a hybrid of bash scripts for the deterministic work and LLM
phase files for the judgment work, each loaded only when the pipeline reaches
it. Not every phase runs on every review — Decompose, Subsystem Triage, Cost
Estimate, Quality Gates, Direction, Disposition, Iterate and Post are
conditional.

See **[the pipeline reference](docs/dev/pipeline.md)** for the full phase
table, the pipeline flowchart, what each phase does, the session cache each run
writes, and which directories spec mode scans.

## Convention Packs

Convention packs define coding and documentation standards that reviewer agents check against. They ship in the
skill's `references/` directory (`.claude/skills/review-council/references/` once installed). The module ships with
these packs:

| Pack                   | Type       | Contents                                           |
|------------------------|------------|----------------------------------------------------|
| `severity.md`          | Any        | Shared severity level definitions                  |
| `base.md`              | Any        | Ships empty; anchor for project-level custom rules |
| `lang-go.md`           | Go         | Self-contained Go conventions                      |
| `lang-typescript.md`   | TypeScript | Self-contained TypeScript conventions              |
| `lang-python.md`       | Python     | Reviewer hints only; no calibration notes yet      |
| `lang-rust.md`         | Rust       | Reviewer hints only; no calibration notes yet      |
| `lang-java.md`         | Java       | Reviewer hints only; no calibration notes yet      |
| `fw-react.md`          | React      | React framework conventions (additive)             |
| `reviewer-protocol.md` | Any        | Shared reviewer procedures and output format       |
| `model-guidance.md`    | Any        | Model selection guidance and eval data             |
| `forge-adapters.md`    | Any        | Forge adapter contract for cloning and comment posting |
| `pipeline-states.md`   | Any        | Phase status vocabulary and transitions            |

The `references/` directory also holds the JSON schemas the scripts validate
against — `verdict-schema.json`, `consolidation-schema.json`,
`triage-schema.json` and `validation-schema.json`. Those are machine contracts, not packs.

Pack filenames encode their type: `lang-{name}.md` for standalone language packs, `fw-{name}.md` for
additive framework packs that load alongside the language pack. Any other `.md` file in the user or project packs
directory is an additive pack that loads on every review.

### Customization

Packs are searched in three places, highest precedence first:

1. **Project packs** — `.review-council/packs/` in your repo, as committed on the base branch (see
   [Where configuration is read from](#where-configuration-is-read-from))
2. **User packs** — `$XDG_CONFIG_HOME/review-council/packs/` (default `~/.config/review-council/packs/`)
3. **Module packs** — shipped with this module (read-only)

To override a shipped pack, create a file with the same name at a higher level: the highest-precedence copy that
loads replaces the others whole, with no merging. To add a language or framework, drop a `lang-*.md` or `fw-*.md`
file into the user or project location; no module edit is needed. Only regular files named like
`lang-hcl.md` are read; symlinks and other names are ignored.

#### Writing a language or framework pack

A pack declares when it applies in YAML frontmatter at the top of the file:

| Key         | Pack     | Meaning                                                                           |
|-------------|----------|-----------------------------------------------------------------------------------|
| `contract`  | both     | Required. Must be `1`, the layout this module reads (Calibration Notes, `cr-XXXX` IDs) |
| `pack_id`   | both     | Optional. When present it must equal the file name without `.md`                  |
| `version`   | both     | Free text, for your own bookkeeping                                               |
| `language`  | `lang-*` | Display name, e.g. `HCL`                                                          |
| `extensions`| `lang-*` | Required. Lowercase, no dot: `extensions: [tf, hcl]`                              |
| `framework` | `fw-*`   | Required. The file name without `fw-`: `fw-react.md` has `framework: react`       |
| `probe`     | `fw-*`   | Required. A file name and the text it must contain: `probe: package.json '"react"'` |

The language is the pack whose extensions cover the most changed files; where two packs claim an extension the
higher-precedence one wins. A framework pack applies when its probe file is among the changed files and contains the
probe text. A pack with a missing or unsupported `contract`, or malformed keys, is skipped with a reason on stderr
and in `tracking.md` (`Skipped packs:`); a lower-precedence copy of the same name is then tried. The packs a run
loaded are recorded in `tracking.md` as `Language pack:`, `Framework pack:` and `Additional packs:`, and each
reviewer prompt lists them on a `Packs:` line.

Every language and framework pack needs a `## Calibration Notes` section; a pack without one is skipped like any
other invalid pack. A
pack may add a `## Reviewer hints` section, a table of `| Persona | Detection Hints |` rows (`Adversary`, `Guard`,
`Tester`, ...) that are added to that persona's prompt. A hint must begin `Check for `, fit on one line and stay
within 400 characters; at most five rows per persona are used from one pack, and other rows are dropped with a
warning.

`severity.md` is resolved once per run: the project's, else the user's, else the shipped one, and every reviewer and
the arbiter use that one. To make a reviewer advisory or always blocking without rewriting the definitions, use the
`Severity override` setting instead. See [Tuning severity for your project](docs/tuning-severity.md).

## Extension Points

Configure optional integrations by adding a "Review Council Configuration" section to your project's AGENTS.md or
CLAUDE.md:

```text
## Review Council Configuration

- Constitution: ./GOVERNANCE.md
- Knowledge tool: my_semantic_search
- Docs repo: myorg/docs
- Quality tool: my_quality_reporter
- Batch bytes: 131072
- Batch size: 50
- Context check lines: 6
- Max comments: 3
- Comment limit: 65536
- Persona selection: on
- Pin personas: adversary, guard
- Council accounts: ci-bot[bot]
- Subsystem triage: on
- Severity override: guard<=LOW
```

| Extension Point | Purpose                              | Default                  |
|-----------------|--------------------------------------|--------------------------|
| Constitution    | Path to project governance document  | Skip constitution checks |
| Knowledge tool  | MCP tool name for semantic search    | Skip prior learnings     |
| Docs repo       | GitHub repo for documentation issues | Report gaps as findings  |
| Quality tool    | Agent name for quality analysis      | Skip quality analysis    |
| Batch bytes     | Max diff bytes per delegation batch  | 131072 (128 KB)          |
| Batch size      | Max files per delegation batch       | 50                       |
| Context check lines | Lines per code reviewer for its context check | 6 (minimum 2)  |
| Max comments    | Comments one verdict may be spread across | 3                   |
| Comment limit   | Characters per comment, overriding the forge's own | The forge's limit |
| Persona selection | Whether change shape may narrow the council | `on`             |
| Pin personas    | Personas that are never dropped      | none                     |
| Council accounts | Further accounts whose verdicts are the council's own (CI, bots), comma- or space-separated | The reviewing account and CODEOWNERS users |
| Subsystem triage | Whether a triage pass may narrow deep-mode subsystem councils | `off` |
| Severity override | Cap (`<=`), floor (`>=`) or set (`=`) a reviewer's finding severity, e.g. `guard<=LOW, sre>=HIGH` | none |

`Severity override` is applied by script after review, so it outranks a `severity.md` pack: the pack shapes how
reviewers rate, the setting bounds the result. See [Tuning severity for your project](docs/tuning-severity.md).

All extension points are optional. The review council works without any of them — agents gracefully skip checks that
require unconfigured extensions.

### Where configuration is read from

The change under review never configures its own review. Inside a git repository, the configuration block, the
`Constitution` file, CODEOWNERS and `.review-council/packs/` are read from a base revision, not from your working tree:

| Scope                                                              | Base revision                                                             |
|--------------------------------------------------------------------|---------------------------------------------------------------------------|
| `changed`, `all`, `paths`                                           | Merge-base of HEAD with the base branch                                   |
| A PR or URL reviewed in a separate clone                           | The commit the forge diffed the PR against, read from the clone, wherever you start the review |
| The same, when the clone cannot supply it (GitLab, a failed clone) | In a checkout of the same repository, the merge-base of HEAD with `origin/<base>`, else the local `<base>` unless it holds the PR's head, then the same for `main` and `master`; otherwise none |
| `range`                                                            | Start of the range; for `A...B`, the merge-base of A and B                |
| A PR reviewed in place                                             | Merge-base of HEAD with `origin/<base>`, else the local `<base>`          |

Outside git, the files on disk are used, except for a PR or URL review, which reads its clone as above.

For `range`, the trust anchor is the range start, and it must be a commit you trust. A single ref such as `HEAD~1` on an
untrusted branch can land on a commit the contributor wrote, and its configuration is then what the review obeys.

- An edit takes effect once it is committed to the base branch, the same model as GitHub's `pull_request_target`.
  Uncommitted edits are ignored inside git. Where your checkout supplies a PR's configuration, both `origin/<base>` and
  the branch you are on must hold the edit, so fetch and update first.
- For a PR given by URL and reviewed from your checkout's configuration, `origin` must name the same host as the URL,
  without a port. A PR given by number has no such limit.
- If no base can be resolved (no base branch, or a shallow clone that lacks its history), no project configuration is
  used and the reason is recorded in the session's `tracking.md`. In a shallow clone, fetch the base branch history.
- `Constitution` must be a repository-relative path to a regular file. Absolute paths, `..` segments, empty segments,
  symlinks and directories are refused, and the refusal is recorded.
- When the change modifies any of these files, including in spec mode where they are not part of the reviewed
  changeset, the report lists them. The change's version was not obeyed; the run used the base's.

Residual risk: the host agent itself loads `CLAUDE.md` and `AGENTS.md` from the directory a session starts in, before
the review begins. Reviewing an untrusted PR from a checkout of its head hands those files to the host. Review untrusted
PRs with `--scope pr N` from a checkout of the base branch. That clones the PR instead of reviewing in place: a PR is
reviewed in place only when `HEAD` is the PR's head commit.

### Council selection

Some changesets have nothing in them for some reviewers. A `go.sum` bump has no
documentation to curate and no test logic to review; a README edit has no
runtime surface. Dispatching those reviewers anyway costs a full agent each, and
in deep mode it costs one per subsystem per iteration.

Before delegation, the council is narrowed to the reviewers whose lens the
changeset actually touches:

| Every changed file is… | Council | Reviewers skipped |
|---|---|---|
| prose documentation | 3 of 5 | Tester, Operator |
| a test artifact | 4 of 5 | Curator |
| a generated lockfile | 2 of 5 | Guard, Curator, Tester |
| anything else | 5 of 5 | none |

The rules are mechanical — a shell pass over the changed-file list, no model
judgment, no extra round trip — so the same changeset always produces the same
council. Deep mode evaluates each subsystem separately, because a docs subsystem
and a code subsystem in one review do not need the same reviewers.

**Nothing is narrowed on a guess.** The council stays whole whenever the signal
is anything short of conclusive:

- The changeset mixes classes (`go.mod` + `go.sum` is mixed — a manifest is
  authored, and its intent is what the Guard reads).
- The prose sits under a prompt or instruction surface — `agents/`, `skills/`,
  `prompts/`, `.claude/`, `AGENTS.md`. In a prompt-driven repository markdown is
  the behaviour, so "no code changed" is false about it.
- You passed review instructions. An explicit focus widens the council back to
  full.
- It is a spec review, where the artifacts are documentation by construction.
- A persona is pinned, or the narrowing would leave no reviewer at all.

**A narrowed review says so.** Every skipped reviewer is listed with its reason
in `tracking.md`, in the report's Discovery Summary, and as its own row in the
PR comment's reviewer table — so "found nothing" and "was not asked" never look
alike. Set `Persona selection: off` to dispatch the full council always, or
`Pin personas:` to exempt individual reviewers. Expected saving and the full
posture: `references/model-guidance.md`.

### Subsystem triage (deep mode, opt-in)

Council selection answers everything a filename can answer. It cannot answer
the rest: this subsystem is Go code, but is there anything in it for the
*Adversary*?

In deep mode, `--triage` adds one cheap pass that reads the diff and names
(persona, subsystem) pairs holding nothing for that lens. Each named pair is
one dispatch saved, on a grid that is personas x subsystems x iterations.

It decides **where** a persona looks, never **whether** its lens runs — and
that is enforced, not assumed. Three invariants refuse any matrix that would:

- **remove a lens from the review** (excluded from every subsystem it covers),
- **leave a subsystem fewer than two reviewers**, or
- **take away the reviewer holding an unresolved finding there** — on a
  re-review that reviewer has to be present to judge the fix.

Every refusal is recorded alongside every applied exclusion, in `tracking.md`.
The worst a wrong triage can do is make one lens miss one subsystem it still
reviews elsewhere.

**Off by default.** Unlike council selection, this narrows on a cheap
model's judgement and has no measured recall behind it yet;
`.lola-eval/tests/case-026-triage-recall/` is the case that would justify
flipping it, and it has not been run. Turn it on where you want it — the four
forms below are notation, not one runnable script:

```text
/review-council deep 42              # triage off, the default
--triage / --no-triage               # on or off for one run
export REVIEW_COUNCIL_TRIAGE=on      # on for this shell or CI job
- Subsystem triage: on               # on for this project, in the configuration block
```

Precedence is flag, then environment, then the configuration block, then the
default. The same four layers apply to `Persona selection`
(`--persona-selection` / `--no-persona-selection`,
`REVIEW_COUNCIL_PERSONA_SELECTION`). A value that is neither `on` nor `off` is
reported and skipped, never read as `off`.

One honest note on cost: triage runs *before* the deep-mode cost estimate, so
its dispatch is spent before you see the bill. That is deliberate — the
estimate then prices the grid that will actually run, and it names the triage
dispatch as already spent.

### Batching

A large changeset is reviewed in several rounds rather than one, because a
delegation prompt has to fit in a reviewer's context alongside the files it is
told to open. The split is computed before dispatch, by `rc-plan-batches.sh`,
and written to `batch-plan.json` and `batches.txt` in the session directory.

Each round leaves its own artifacts, named so that a session directory reads the
same way whoever produced it: `batch{N}-files.txt` and `batch{N}-diff.patch` for
the round's inputs, `prompts/batch{N}-context.md` for the full text of the
round's changed files that its reviewers are handed, and
`verdicts/batch{N}/{agent}.raw.md` for what each reviewer returned. A run that
fits in one round keeps the unbatched `verdicts/{agent}.raw.md` layout. Findings are merged across rounds during verification, not before it, so
every round's verdict survives as its own file.

A batch closes when adding the next group of files would exceed either budget:

| Budget        | Default          | What it protects                                   |
|---------------|------------------|----------------------------------------------------|
| `Batch bytes` | 131072 (128 KB)  | Context. About 32k tokens of diff per dispatch.     |
| `Batch size`  | 50 files         | The reviewer's read of every file in its batch.     |

Bytes are the primary budget. File count is a poor proxy for context — across 20
measured reviews, diff bytes per changed file ranged from 0.9 KB to 18.4 KB, so
a 25-file changeset was split while a 18-file one four times its size was not.
The file cap covers what bytes cannot: a rename-heavy changeset is almost no
diff and a great many files to open.

`Context check lines` is not a batch budget: it sets how many lines each code
reviewer in a round is offered to quote for its context check.

Files are grouped by parent directory so a reviewer sees a coherent slice, and a
directory is kept whole whenever it fits. A file larger than the byte budget
takes a batch of its own rather than being handed over in halves. In deep mode
the budgets apply within each subsystem, since that is the unit deep mode
dispatches.

The decision is recorded whether or not it splits anything — `Batching: applied`
or `not applied`, with the measurement, both budgets and the per-batch figures,
under `## Phase: Batch Plan` in `tracking.md`. A review that was never batched
and a review where the step was skipped are different events, and the artifact
is what tells them apart.

### Oversized verdicts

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
  body["Rendered verdict body"]
  budget["Budget = Comment limit x Max comments"]
  fit{"Body within the budget?"}
  chain["Fit one comment, or split across up to Max comments at full fidelity, cross-linked from the first"]
  t1["Shed the collapsed Full reviewer analysis blocks, by rising severity"]
  t2["Collapse findings to a headline and permalink"]
  t3["Drop whole findings, lowest severity first"]
  t4["Terminal: CRITICAL analysis yields, then CRITICAL findings"]
  says["Add the disclosure line beginning Trimmed to fit the, naming what was omitted and how much"]
  post["Comment the forge accepts"]
  full["Complete verdict stays in the rendered report, with whoever ran the review"]

  body --> budget
  budget --> fit
  fit -->|"yes, nothing is trimmed"| chain
  chain --> post
  fit -->|"no, trimming starts"| t1
  t1 -->|"still over"| t2
  t2 -->|"still over"| t3
  t3 -->|"still over"| t4
  t1 -->|fits| says
  t2 -->|fits| says
  t3 -->|fits| says
  t4 -->|fits| says
  says --> post
  post --> full

  classDef sysA fill:#2f6dab,color:#ffffff,stroke:#7c8ba1
  classDef sysB fill:#1d7848,color:#ffffff,stroke:#7c8ba1
  classDef sysC fill:#7457b8,color:#ffffff,stroke:#7c8ba1
  classDef sysD fill:#2d747e,color:#ffffff,stroke:#7c8ba1
  classDef sysF fill:#5c6a82,color:#ffffff,stroke:#7c8ba1
  class body,budget sysA
  class chain,post sysB
  class t1,t2,t3,t4 sysC
  class says,full sysD
  class fit sysF
```

A review with enough findings renders a comment the forge will not accept. GitHub caps an issue comment at 65,536
characters, and a 30-finding review already reaches about 58,000 — so this is reached in practice, not in theory.

Two settings control what happens then, and neither is normally needed:

- **`Max comments`** sets the ceiling. At the default of 3 a verdict too large for one comment is split across up to
  three, at full fidelity, cross-linked from the first. Roughly a hundred findings fit in three GitHub comments. Set it
  to 1 to hold every verdict to a single comment, or higher for very large reviews.
- **`Comment limit`** lowers it. The per-forge value is already known (65,536 for GitHub, 1,000,000 for GitLab), so
  configure this only when your effective limit is smaller — self-hosted GitLab, or GitHub Enterprise behind a proxy
  that truncates bodies.

When a verdict exceeds `Comment limit` x `Max comments`, the renderer trims rather than letting the API reject the
whole review. It sheds the collapsed "Full reviewer analysis" blocks first and by rising severity, then collapses
findings to a headline and permalink, and drops findings only as a last resort. Evidence outlives analysis prose,
because evidence is what makes a finding checkable. Critical findings are the last thing to go.

**A trimmed comment always says so**, in a line beginning `Trimmed to fit the`, naming what was omitted and how much.
The complete verdict is always in the rendered report (`report.md` in the session directory), whatever the comment had
room for. That file stays with whoever ran the review; nothing uploads it, so a PR reader cannot reach it. The
disclosure says so and names `Max comments` as the way to post the whole verdict.

## Verification

After installing the module, run these checks to confirm your installation is working:

**1. Agent discovery**

Invoke `/review-council code` in any git repository. You should see the council announce the discovered reviewer agents
by name. If you see "no agents found," check the Troubleshooting section below.

**2. Pack resolution**

Ask any reviewer agent to show which convention pack it loaded. It should reference `reviewer-protocol.md` for its
output format.

**3. Upstream reference sweep** (for module contributors)

From the repo root, verify no upstream-specific references leaked into the module:

```bash
grep -rn \
  --include="*.md" \
  -e "dewey_semantic_search\b" \
  -e "gaze-reporter" \
  -e "muti-mind" \
  module/
```

Zero matches means the module is clean. `grep` exits 1 when it finds nothing, so
an empty result with exit status 1 is the passing case here — a "No such file or
directory" error means you are not at the repo root.

## Troubleshooting

**No agents found**: Verify that the `divisor-*.md` files are in your AI tool's agents directory (e.g.,
`.claude/agents/` for Claude Code). Run `ls .claude/agents/divisor-*` to confirm — you should see ten files, a
`-code.md` and a `-spec.md` for each of the five personas. If using a different AI tool, check its equivalent agents
directory.

**Every finding reported unvalidated**: `review-council-arbiter.md` is missing from the agents directory, usually
because an older install copied only `divisor-*.md`. Copy it beside the reviewers and run
`ls .claude/agents/review-council-arbiter.md` to confirm. Without it the validation gate does not run, and every finding
keeps the severity its reviewer filed.

**`reviewer-protocol.md` missing**: All reviewer agents depend on this pack. It ships in the skill's `references/`
directory. Run `ls .claude/skills/review-council/references/` to confirm the whole directory was copied — every pack,
not just the language-specific ones.

**Script results look truncated or garbled (incomplete `invalid[]` entries, missing fields)**: A context interceptor —
a host hook or MCP plugin that indexes large tool output and hands the model a search snippet instead — is active in
the session that runs the review. The scripts print their results as JSON on stdout, and the orchestrator acts on every
field (which reviewer to re-dispatch, and why). An interceptor that cuts a result of a few kilobytes breaks that
contract silently, so a run can stall, skip a re-dispatch, or be misread as failed while it is still going. Run the
review in a session without such an interceptor. To confirm, run a script by hand, for example
`rc-extract-verdict.sh <session_dir>`, and compare its output with what the orchestrator saw.

**Curator cannot file issues**: Install and authenticate the `gh` CLI: `gh auth login`. Without authentication, the
Curator reports documentation gaps as findings instead of filing GitHub issues.

## Development

`task check` runs every quality gate. The test suite has four layers — unit,
end-to-end, degraded-mode, and mutation — each catching a class the others
cannot. See [docs/dev/testing.md](docs/dev/testing.md) for what each layer is
for and how to write a test that actually tests something.
Measuring whether a tool or module change makes reviews cheaper or better is
a different job from adding an eval case; [docs/dev/ab-evaluations.md](docs/dev/ab-evaluations.md)
covers how to run one without fooling yourself.
How a review picks its packs is in [docs/dev/pack-resolution.md](docs/dev/pack-resolution.md).

The banner and icon are hand-edited SVGs; [docs/dev/branding.md](docs/dev/branding.md)
explains their geometry and how to regenerate the PNGs.

```
task doctor          # check prerequisites are installed and reachable
task test            # unit suites
task test:e2e        # end-to-end pipeline (Venom)
task test:degraded   # once per optional tool missing from PATH
task test:mutate     # reintroduce fixed defects, confirm they are caught
task check           # lint + all of the above
```

### Development setup (macOS)

The repo-root [`Brewfile`](Brewfile) is the source of truth for the macOS
prerequisite set, and the macOS CI leg installs from that same file — so a
laptop and a CI run get identical formulae.

```bash
brew bundle   # bash, jq, coreutils, uv
task doctor   # confirm each one is what PATH actually resolves to
```

`task doctor` is the half that catches real problems: installing a formula is
not the same as its binary winning on PATH. It reports which `bash` it found
and where, since macOS keeps a 3.2 in `/bin` that happily shadows Homebrew's.

It also warns if coreutils' `libexec/gnubin` is on your `PATH`. Homebrew leaves
those GNU tools `g`-prefixed deliberately; putting the unprefixed directory on
`PATH` shadows the BSD tools macOS ships, so a GNU-only construct passes
locally and then breaks on a stock Mac. The `Brewfile` explains this at length.

## License

[Apache 2.0](LICENSE)

Originally derived from the [Unbound Force](https://github.com/unbound-force/unbound-force) review-council command.
See [NOTICE](NOTICE) for attribution.
