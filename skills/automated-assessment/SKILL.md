---
# SPDX-License-Identifier: CC-BY-SA-4.0
# SPDX-FileCopyrightText: Lufox Digital GmbH
name: automated-assessment
description: "Use when assessing project compliance against checkpoint-enabled skills, running /automated-assessment, triaging assessment results, or planning measurable improvements to coverage, mutation testing, or quality gates. Also use for checkpoint-backed release-readiness checks. A standalone code review or a small prose edit does not by itself require a project-wide assessment."
license: "(MIT AND CC-BY-SA-4.0). See LICENSE-MIT and LICENSE-CC-BY-SA-4.0"
compatibility: "Requires bash, jq, gh CLI."
metadata:
  author: Lufox Digital GmbH
  version: "2.22.3"
  repository: https://github.com/lufox-digital/automated-assessment-skill
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/*) Bash(skills/automated-assessment/scripts/*) Bash(jq:*) Bash(gh:*) Read Glob Grep Agent
---

# Automated Assessment Skill

Systematic compliance assessment against checkpoint-enabled skills.

## Usage

```
/automated-assessment                               # All matching skills
/automated-assessment skill-repo typo3-testing      # Specific skills only
/automated-assessment --force                       # Ignore preconditions
/automated-assessment --mechanical-only             # Scripted checks only
/automated-assessment --autofix                     # Fix issues automatically
/automated-assessment --review                      # Categorize failures
/automated-assessment --autoimprove                 # Fix + propose improvements
/automated-assessment dependency-compatibility      # Dependency compat checks
/automated-assessment --pre-push                    # Pre-push validation gate
/automated-assessment --check-coverage              # Verify checkpoint coverage
```

The command is the name of this skill. In a Claude Code plugin the full form is
`/automated-assessment:automated-assessment`, which also works when another
command uses the short name.

### Options

| Option | Effect |
|--------|--------|
| `<skill-names>` | Run checkpoints for named skills only (also accepts domain names like `dependency-compatibility`) |
| `--force` | Skip precondition checks |
| `--mechanical-only` | Skip LLM reviews |
| `--autofix` | Fix failures via responsible skill, re-verify |
| `--review` | Categorize failures, suggest skill improvements |
| `--autoimprove` | Fix + propose checkpoint changes; add `--create-issues` to file issues |
| `--json` | Raw JSON output |
| `--pre-push` | Run pre-push gate (PHPStan, tests, PHP-CS-Fixer, Rector) |
| `--check-coverage` | Verify adequate checkpoint coverage |

### Steps

1. Record the target revision, environment and expected scope; discover matching checkpoints
2. Run mechanical checkpoints, preserving execution failures separately from project defects
3. Group only the needed LLM checks by domain; validate candidate findings independently
4. Report confirmed findings, unresolved checks and coverage separately

For LLM review, use the candidate/validation contract in `references/checkpoint-workflow.md`.
Give validators raw evidence and relevant repository access, without the author's conclusion.
Choose parallel specialists only for independent risks; reuse evidence for an unchanged
revision and property rather than opening another loop per skill. Share the task's review
budget. The loop ends with the first round without a finding, or after two rounds in a row
that find only edge cases of configuration, timing or rate limits; then name what is
unresolved. A text or patch for people outside the organisation needs two rounds without
any finding, also none about an edge case. The full rule is in the git-workflow skill:
[end of a review loop](https://github.com/lufox-digital/git-workflow-skill/blob/main/skills/git-workflow/references/pull-request-workflow.md#review-until-no-new-findings-needs-a-bounded-finding-criterion-from-round-one).

## Assessment-First Rule

Run the applicable assessment before a project-wide quality enhancement (coverage,
mutation testing, quality gates or static-analysis level). Its gap report becomes the
task list. Keep a small, already scoped change focused; do not manufacture an unrelated
assessment or substitute a near-miss skill when no checkpoints cover the request.

Before you report a larger change as done, run the assessment skill that matches it, and
correct what it finds without a further order: `typo3-conformance` for a TYPO3 extension,
`security-audit` for a change with an attack surface, this skill for compliance, coverage
or test-suite work. A change of a few lines without an attack surface needs none.

### Workflow
1. `/automated-assessment` with relevant skills
2. Review gap report — this becomes the task list
3. Fix in priority order (errors before warnings; use `--autofix` for automated resolution)
4. Re-run `/automated-assessment` to verify

## When nothing offered fits, say so

**Name no skill rather than the nearest one.** If no available skill's checkpoints cover the
request, report that and stop. Substituting an adjacent domain skill scored *below* having no
skill at all in a measured ablation — see `references/capability-selection.md`.

This verdict is reached before any checkpoint runs, so there is no run to serialise: `--json`
has no report to emit and the answer is prose to the caller, naming the gap and the near
misses. Do not synthesise a `skill_gaps` row for it — that shape carries the `skill` whose
checkpoint failed, and here no skill was selected and nothing was measured.

## Running one skill's checks without `/automated-assessment`

The one-hop form is the slash command with the skill named — `/automated-assessment
typo3-extension-upgrade` — and it is the one to reach for from inside another
skill's workflow. It needs no path.

The direct call exists for scripts and for harnesses that have no slash
commands. It takes the sibling path from the loader's base directory, the
checkpoint file, and the project root as the last argument, and every `target:`
resolves against that root — run it from anywhere else and the checks read the
wrong tree. The checkpoint file is the one the skill's front-matter names under
`checkpoints:`, and only where it names none is it `checkpoints.yaml` at the
skill's base directory (the discovery rule in
`references/checkpoint-workflow.md`); passing the root-level file to a skill
that overrides it runs the wrong file or none.

```bash
cd <project-root>
"$SKILL_DIR/../automated-assessment/scripts/run-checkpoints.sh" --force \
  "<the checkpoint file that rule resolves to>" .
```

Measured, and the reason the slash command is named first: the direct form,
placed as a step in a skill body, was in the agent's context in three of three
trials and attempted in none — no trial in twelve bound a variable of any kind,
so a path that has to be assembled is a path that is not taken. The same check
written into the body as a block that runs as pasted was run three of three.
`--force` skips preconditions where the caller already knows they hold; `--json`
for a machine-readable report. Each result line carries the checkpoint id and its
`desc`; `fail` and `blocked` lines add an evidence string. The evidence of `pass`
and `skip` is only in the `--json` report, which has no `desc`. For a
`script`-type check the evidence is only "Script failed" — the runner does not
pass the script's own output through — so the check's `desc` is what tells you
where to look. A `blocked` line means the runner refused the command and the
check never ran.

## Checkpoint Types

**Mechanical:** `file_exists`, `file_not_exists`, `contains`, `not_contains`, `regex`, `json_path`, `gh_api`, `command`. **LLM:** `llm_review` (grouped by domain). See `references/checkpoints-schema.md`.

## Domains

`repo-health` `security` `code-quality` `documentation` `git-workflow` `docker` `ddev` `upgrade` `dependency-compatibility` `pre-push`

## Autofix & Review

`--autofix` invokes responsible skill for failures, re-verifies. Statuses: `auto-fixed`, `needs-review`, `unfixable`. `--review`/`--autoimprove` create feedback loops.

## Pre-Push Gate

Only installed tools (`vendor/bin/*`) are checked. A missing executable is skipped,
not passed; a clean exit with skipped tools does not establish complete verification.
IDs: PP-01 (PHPStan), PP-02 (PHPUnit), PP-03 (PHP-CS-Fixer), PP-04 (Rector).

## Severity

`error` = blocks release, `warning` = recommendation, `info` = optional.

## Outcomes

`pass` `fail` `skip` `blocked` — counted separately (`total == pass + fail + skip + blocked`). A command whose executable does not exist (`vendor/bin/*` without Composer, a tool not on PATH) is `skip` with evidence `executable not found: <word>`, not a finding.

**Never report a `blocked` checkpoint as a finding.** It means the runner refused the command through its allowlist, so nothing was measured: the defect is in the checkpoint file, not in the assessed project. Report blocked checkpoints as broken checks, run `scripts/validate-checkpoints.sh <file>` against the owning skill, and file them there. A refused precondition is the same thing one level up — the JSON reason says `REFUSED by the runner allowlist`, which is not the same as "this skill does not apply". See `references/checkpoints-schema.md` → "Outcomes".

Zero confirmed findings is valid only with its measured scope. Missing tools or resources,
timeouts, unavailable evidence and interrupted reviews leave that scope incomplete; they
are neither a successful negative test nor proof of a project defect. Preserve the
runner's four statuses and record the execution cause in the assessment report. Static
review is not test execution, and a report does not itself enforce a merge gate or count
as human approval. See `references/verification-patterns.md` for evidence levels and
`references/calibration.md` for finding dispositions and later missed defects.

## References

- `references/checkpoints-schema.md` -- Checkpoint YAML schema and types
- `references/learning-derived-checkpoints.md` -- Retro-to-checkpoint routing contract
- `references/checkpoint-coverage-requirements.md` -- Required coverage categories per skill
- `references/capability-selection.md` -- Why declining beats substituting, with the ablation that measured it
- `references/checkpoint-workflow.md` -- Full assessment workflow with autofix loop
- `references/calibration.md` -- Calibration debt, audit cadence, anchor at generation time, ratchet anti-pattern
- `references/dependency-compatibility.md` -- Multi-major-version assessment trigger
- `references/migration-guide.md` -- Adding checkpoints to existing skills
- `references/verification-patterns.md` -- Verification patterns and result schemas
