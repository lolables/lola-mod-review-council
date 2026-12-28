# Changelog

All notable changes to this project are documented in this file. The format is
generated from [Conventional Commits](https://www.conventionalcommits.org) by
[git-cliff](https://git-cliff.org); do not edit it by hand — run
`task release:bump` instead.

## [0.5.0] - 2026-12-28

### 🚀 Features

- *(review-open-prs)* [**breaking**] Skip approved PRs by default and add --since
- *(personas)* Flag failures reported as success, and slow failures
- *(clone)* Cap what a GitHub pull request may take up when checked out
- *(direction)* Add a private brief on whether a change is a good idea
- *(review-open-prs)* Name approved PRs that were pushed to afterwards

### 🐛 Bug Fixes

- *(verify)* Stop merging different defects that quote one line
- *(extract)* Accept a shared context line when no other is left
- *(prepare)* Never read a linked issue from the wrong repository
- *(prompts)* Stop showing reviewers other people's reviews
- *(clone)* Cap a GitHub clone's size, and say how to lift any cap
- *(prepare)* Take a PR diff from git first, the forge's only as fallback
- *(prepare)* Stop at once, with the cause, when a change cannot be read
- *(prompts)* Show --review-instructions to every reviewer
- *(prompts)* Keep words in review instructions from setting flags
- *(verify)* Stop garbled agent text from reaching a report or PR comment

### 🎨 Styling

- *(prepare)* Stop masking exit statuses shellcheck 0.11 flags
- *(prepare)* Stop masking an exit status shellcheck 0.11 flags

### 🧪 Testing

- *(doc-guards)* Stop RC-205 failing on a loaded machine
- *(prepare)* Hide gh without linking directories into the test PATH

### ⚙️ Miscellaneous Tasks

- *(clone)* Raise the default changed-file cap to 500
- *(test)* Run the macOS jobs on demand only

## [0.4.0] - 2026-12-07

### 🚀 Features

- *(prompts)* Dispatch script-assembled prompts with a read receipt
- *(extract)* Salvage repairable verdicts after the one re-dispatch
- *(prompts)* Offer each code reviewer its own context-check lines
- *(extract)* Require code verdicts to echo their bundle's receipt
- *(prompts)* Name other rounds' files in every batched prompt
- *(scripts)* Add rc-prepare-dispatch.sh to chain Steps 2.6-2.8
- *(testing)* Check test doubles against production
- *(packs)* [**breaking**] Discover language and framework packs from frontmatter
- *(personas)* Check error presentation and stack-trace disclosure

### 🐛 Bug Fixes

- *(context)* Show reviewers where each file's diff hunks lie
- *(extract)* Name the receipt prompt path whole in the re-read detail
- *(prepare)* Stop re-reviews missing replies outside their time window
- *(comment)* Credit reviewers whose findings were merged into another's
- *(disposition)* Stop pinning a reply about a fixed finding on another
- *(batch)* Count declared council accounts' verdicts, as a review does
- *(disposition)* Carry settled deferrals and kept claims across re-reviews
- *(ci)* Clear the shellcheck notes and macOS-only test constructs
- *(ledger)* Render the settled block under jq 1.8.2
- *(arbiter)* Grade a no-tests finding from the repository's test suite
- *(test)* Keep the unit shard from leaking into the suites it runs
- *(prompts)* Keep jq's exit status visible when naming other rounds' files
- *(severity)* Calibrate error-presentation findings in severity.md

### 🚜 Refactor

- *(delegate)* Trim prompt-template prose that dispatch-prompt.md owns
- *(skill)* Point to README for the configuration example

### 📚 Documentation

- *(skill)* Run Steps 2.6-2.8 as one wrapper call
- Debugging update

### 🧪 Testing

- *(assemble-prompts)* Compare the preamble prefix without cmp -n

### ⚙️ Miscellaneous Tasks

- *(test)* Split the degraded layer into one job per hidden tool
- *(test)* Split the unit layer into three shards per OS

## [0.3.0] - 2026-11-09

### 🚀 Features

- *(review-open-prs)* [**breaking**] Merge agent passthrough into EXTRA_AGENT_ARGS
- *(review-open-prs)* Accept operator instructions from a file
- *(guard)* Flag shadow copies of owned values
- *(sre)* Flag upstream-owned values compiled into code

### 🐛 Bug Fixes

- *(arbiter)* Keep HIGH on upstream-owned values the code marks volatile

### 🧪 Testing

- *(eval)* Default case-035 lookup to httpsPort when host has no port

## [0.2.0] - 2026-11-04

### 🚀 Features

- *(prepare)* Resolve the severity pack once per run
- *(verify)* Apply a configured Severity override
- *(guard)* Trace producers of newly restricted input
- *(gitlab)* Fold retired verdict body into <details> block

### 🐛 Bug Fixes

- *(skill)* Resolve an argless review's target from the conversation
- *(extract)* Say which jsonschema was rejected and why
- *(context)* Copy the protocol's discipline sections into the preamble

### 📚 Documentation

- Add a guide to tuning severity per project
- *(agents)* Make token-conservative testing the default
- *(protocol)* Budget reviewer description at ~1,200 characters

### 🧪 Testing

- *(mutate)* Make RC-165 and RC-185 mutants fail, not abort

## [0.1.0] - 2026-10-27

### 🚀 Features

- Add forge-aware PR input, CI causality detection, and acceptance criteria tracking
- Harden sub-agent grounding and verification pipeline
- Auto-discover constitution from .specify/memory/constitution.md
- Add lola-eval harness and raise reviewer merge threshold to HIGH
- Close review defects and disclose provenance
- Materialize foreign PR targets for review
- Post the council verdict as a PR comment
- Surface full findings, fail loud on parse errors
- Make posted findings scannable
- JSON-native reviewer verdict pipeline
- *(session)* Cap the session cache like the clone cache
- *(scripts)* Add batch reviewer for a repo's open PRs
- *(report)* Give findings the same detail as the PR comment
- *(scripts)* Skip PRs written entirely by dependency bots
- *(consolidate)* Refuse to write a fold that loses findings
- *(scripts)* Stream council progress while a review runs
- *(comment)* Chain oversized verdicts across multiple comments
- Price deep fan-out before dispatch
- Narrow the council by change shape
- *(driver)* Re-review PRs when a write-access account asks in a comment
- *(delegate)* Compute delegation batches on context bytes
- *(scripts)* Add read-only PR status report and --ignore-approved
- *(prepare)* Review paths and all scope outside a git repository
- *(verify)* Apply validator outcomes by finding id
- *(testing)* Flag tests that cost upkeep without catching bugs
- *(verify)* Apply the correction round by script, re-checking each quote
- *(gitlab)* Review and post council verdicts on merge requests
- *(symlinks)* Flag links leaving the repo; never materialise one
- *(report)* Flag review configuration the changeset modifies
- *(release)* Generate the changelog and cut releases with git-cliff
- *(verdict)* Require and show an impact on HIGH and CRITICAL findings
- *(verify)* Calibrate and validate findings in one arbiter dispatch
- *(verify)* Derive each agent's verdict from its findings by script
- *(verify)* Recompute per-agent verdicts instead of hand-editing them
- *(adversary)* Flag fail-open defaults in config and policy changes
- *(release)* Stamp the release version into the installed skill
- *(report)* Name the installed council version in reports and plans
- *(delegate)* Hand reviewers changed-file text and gate bare APPROVEs
