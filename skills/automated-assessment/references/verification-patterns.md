<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
<!-- SPDX-FileCopyrightText: Lufox Digital GmbH -->

# Verification Patterns for Checkpoints

Reusable checkpoint patterns that enforce "evidence before assertion" — i.e. no claim of pass/tested/verified without an artifact backing it.

## Why this exists

Sessions where an agent declares work "tested and verified" without actually running the tests are the single most expensive failure mode. The cost is a full extra PR cycle, plus lost trust. Cheap to prevent: require a checkable artifact — a CI run URL, a test output file, a lint report — and make the checkpoint fail if that artifact is missing.

## Runner compatibility

All patterns below use `type: command`. The scripted runner (`scripts/run-checkpoints.sh`) does run `type: gh_api` checkpoints: it makes one `gh api <endpoint>` call, with `{owner}`, `{repo}` and `{default_branch}` filled in from the local `origin` remote, and tests the response with one `json_path` (`jq -e`) or `expect_contains`. The patterns below need more than that (a second call, arithmetic on a timestamp), so they are multi-line `command` bodies with inline `gh api` calls. A multi-line body runs as a script, screened by `is_safe_script_text` rather than by the one-line allowlist. `gh api` resolves the `{owner}` and `{repo}` placeholders itself when executed inside a git repository, so no additional templating is needed.

Use portable Bash, Git and jq on Linux and macOS.

## Pattern 1: Repository heartbeat

MS-06 in the scaffold answers only whether any branch had a recent green run.
Use it for activity monitoring. A documentation build can satisfy it.

## Pattern 2: Evidence for a specific change

Migrate old MS-07 report-age checks by copying the following example into
a trusted checkpoint declaration. Adapt the exact workflow, job, step and
input identity together. In the scaffold, add the tracked opt-in marker
`.harness/validate-ci` and require MS-07 through the harness. A missing
marker then produces incomplete verification. Supply RUN_ID and ATTEMPT
from trusted CI for the exact checkout, including the merge ref if applicable.

```yaml
- id: AA-02
  type: command
  requires: .harness/validate-ci
  severity: error
  desc: "The selected CI attempt substantiates the candidate test claim"
  pattern: |
    set -eu
    revision=$(git rev-parse --verify HEAD)
    inputs=$(git rev-parse --verify HEAD:composer.lock)
    test -z "$(git status --porcelain --untracked-files=normal)"
    [[ ${RUN_ID:-} =~ ^[1-9][0-9]*$ && ${ATTEMPT:-} =~ ^[1-9][0-9]*$ ]]
    api="repos/{owner}/{repo}/actions/runs/$RUN_ID/attempts/$ATTEMPT"
    run=$(gh api "$api")
    jobs=$(gh api "$api/jobs?per_page=100")
    jq -en --argjson run "$run" --argjson page "$jobs" \
      --argjson id "$RUN_ID" --argjson attempt "$ATTEMPT" \
      --arg sha "$revision" --arg job "tests / PHP 8.4 / sqlite / $inputs" '
      def passed: .status == "completed" and .conclusion == "success";
      ($run | .id == $id and .run_attempt == $attempt and .head_sha == $sha
        and .path == ".github/workflows/ci.yml" and passed) and
      ($page | .total_count == (.jobs | length)) and
      ([$page.jobs[] | select(.name == $job)] |
        length == 1 and (.[0] | .run_id == $id and .run_attempt == $attempt
          and .head_sha == $sha and passed and
          ([.steps[] | select(.name == "Run functional tests")] |
            length == 1 and (.[0] | passed))))'
```

This example assumes a protected workflow that tests its head SHA, computes
the Git blob ID of composer.lock for the job name and runs the required
step without continue-on-error. Bind external inputs such as policy versions
in the same way. Reject ambiguous results and truncated job lists. An old
matching run remains valid unless the claim explicitly requires freshness.

A failed evidence check means the claim lacks support. Inspect missing
metadata, unavailable tools and skipped jobs separately from actual test
failures. For local validation rerun the named suite on the exact candidate
in a clean environment with failure on empty or skipped tests. Ignore old
reports, even if copied or touched. Keep the report with its generating
run, revision, inputs and environment. Never accept a summary sentence.

## Pattern 3: Release-Workflow Green Before Tag

For skill and plugin repos: the Release workflow run for the most recent tag must have completed successfully. Prevents the "tag before version-bump PR merged" class of bug from reaching users.

```yaml
- id: AA-03
  type: command
  pattern: |
    LATEST_TAG=$(git describe --tags --abbrev=0 2>/dev/null) || exit 0  # no tags yet
    STATUS=$(gh api "repos/{owner}/{repo}/actions/runs?head_sha=$(git rev-list -n1 "$LATEST_TAG")&per_page=5" \
      --jq '[.workflow_runs[] | select(.name == "Release")] | .[0].conclusion')
    [ "$STATUS" = "success" ]
  severity: error
  desc: "Latest tag's Release workflow must be green"
```

Uses the tag's commit SHA (via `git rev-list -n1`) plus `gh api` with `{owner}/{repo}` placeholders, which `gh` resolves from the git remote. Exits `0` (pass) if the repo has no tags yet.

## Pattern 4: Batch-Operation Dry-Run Artifact

When an operation is scoped to >3 repos, a `plan.md` or `.batch-plan.yml` artifact should exist at the orchestrating repo's root, produced before execution. This is the audit trail for "we knew what we were going to do before we did it."

```yaml
- id: AA-04
  type: file_exists
  target: .batch-plan.yml
  severity: warning
  desc: "Multi-repo batch operations must leave a dry-run plan artifact"
```

This checkpoint is only meaningful on orchestrator repos. Non-orchestrator repos should either not ship it, or guard with a precondition (e.g. a marker file).

## Pattern 5: LLM-Review Rubric — Claim Substantiation

For LLM checkpoints that audit PRs, commits, or release notes, invoke this rubric:

```yaml
- id: AA-05
  domain: repo-health
  rubric: references/verification-patterns.md#claim-substantiation-rubric
  severity: error
  desc: "Claims of tested/verified must cite an artifact"
```

The Markdown anchor `claim-substantiation-rubric` matches the heading below after GitHub-style slugification (lowercase, hyphen-joined).

### Claim Substantiation Rubric

Rubric body (loaded by the LLM checkpoint):

> For any PR comment, commit message, changelog entry, or release-notes passage containing the words "tested", "verified", "working", "confirmed", or "passes":
>
> - **PASS** if a cited artifact is bound to the stated revision/environment and supports the full scope of the claim. For a claim such as "all targets passed", compare unique target identities against an explicit expected manifest, and require a valid result for every target. An aggregate count or a subset report is insufficient; keep findings, repositories, changes and deployed targets as separate quantities.
> - **FAIL** if the claim is bare, stale for the asserted revision/environment, incomplete for the declared target set, or supported only by a weaker observation. Require the domain skill's semantic witnesses: for example, an HTTP 200 response alone does not prove the intended resource type or locale, and a font being loaded alone does not prove its assignment. An aggregate success flag cannot override missing or contradictory per-target evidence.
> - Bound the conclusion to the checks actually performed. Automated checks and focused manual probes must not become a blanket certification claim.
> - For a formal or model-based claim, also load and apply the [formal-claim extension](#formal-and-model-based-claims), including its native-checker, coverage and implementation-mapping requirements.
>
> Record each failure with: location (file:line or PR comment URL), the unsubstantiated claim verbatim, and what would have satisfied the check (e.g. "link to `phpunit` output").

## Keep evidence levels separate

### Formal and model-based claims

Apply this extension when the assessed material asserts a formal guarantee or
the project explicitly requires one. An ordinary test or documentation change
does not create that obligation.

- Identify the exact property or theorem, assumptions, bounds, checker/kernel
  version and configuration, and the actual input/target revision.
- For a positive bounded-model claim, inspect the complete native search result,
  an unsafe variant violating that same intended property with a trace, and
  reachable useful success and relevant failure paths. A syntax error, timeout
  or vacuous success does not substantiate the claim.
- Map the abstraction to code when implementation conformance is claimed.
  Tests and model results are separate evidence; neither becomes a refinement
  proof by being placed in the same report.
- A receipt validator accepting schema, hashes and recorded tool events proves
  consistency of those records only. Its trusted outcome verifier must actually
  execute and interpret the domain checker. An aggregate success flag cannot
  override a false completion field, mismatched property or stale input.
- A genuine counterexample can complete a design assessment. Report unsupported
  assurance or incomplete coverage without inventing an implementation defect
  or an unrequested repair/CI assignment.

For requested state exploration, use the Formal Model Checking skill when it is
available and installed; its initial package is proposed in
[formal-model-checking PR #1](https://github.com/lufox-digital/formal-model-checking-skill/pull/1).
Otherwise use the project's own verifier or record the missing capability.
Existing command/script checkpoints can run that verifier; the LLM review
assesses its claimed scope and semantic witnesses. Its verdict is not a
mathematical proof or a substitute for the native checker result.

For expressly required results, the consuming CI gate must reject missing,
`skip` or `blocked` coverage as incomplete verification. Keep those statuses
distinct from a confirmed product defect. Per-entry `require_pass` handling is
proposed for agent-harness's `scripts/run-shipped-checkpoints.sh` in
[agent-harness PR #112](https://github.com/lufox-digital/agent-harness-skill/pull/112).
It requires that implementation to be merged and installed, or an explicitly
selected checkout containing it. This assessment skill's `run-checkpoints.sh`
does not consume `require_pass`; ordinary assessment semantics remain unchanged.
The proposed harness consumer checks mechanical checkpoint results, so LLM-review
verdicts need their own consumer and cannot stand in for native checker execution.
Merge enforcement additionally requires the consuming CI job to be a required
repository check.

### General evidence boundaries

- **Structure:** a validator accepted files, declarations or schema. This does not
  establish that a model selected a skill, ran a command or produced correct work.
- **Static review:** the reviewer followed a reachable code path and checked the
  relevant contract and counterevidence. Record the revision and scope; do not
  describe this as a runtime test.
- **Execution:** a trace or independently readable artifact shows the actual
  command, environment, exit status and result. A sentence naming a tool is not
  evidence that it ran. Check the outcome, not just the expected words in a log.

For a claim of skill benefit, compare matched old/new runs with the same actor,
model settings, tools, permissions and fixtures in fresh sessions. Add a no-skill
condition for a capability claim; test team-preference compliance separately.
Record skill selection and actual tool use separately from outcome correctness.
Failed startup, denied access, missing dependencies and timeout are execution
limitations, never correct non-invocation examples. Keep them in the result and
out of the count of valid negative trials. No model run means no measured skill
benefit; proposed fixtures and passing schema checks are not such a run.

A claim holds for its checked revision and environment only. Reuse it when that
object and the asserted property are unchanged; recheck affected paths after a
new commit, base change or altered deployment environment. A completed automated
review or a resolved comment thread is not evidence of test execution, enforced
branch protection, or a human's approval of a later commit. Verify those controls
separately when they are within the requested scope.

## When to adopt these

- **All skill/plugin repos**: Pattern 3 (guards releases)
- **Skill repos with automated tests**: Patterns 1, 2
- **Repos that drive multi-repo ops**: Pattern 4
- **Every skill with an `llm_reviews` section**: Pattern 5 rubric

## Anti-patterns to avoid in checkpoints

| Anti-pattern | Why it's bad |
|--------------|--------------|
| `contains: "passing"` on README | Trivially satisfied (badge text); no signal |
| `file_exists` on test reports without a freshness bound | Old stale artifacts pass forever |
| Hardcoded `branch=main` in API queries | Breaks on repos with `master`/custom default |
| `type: gh_api` for a check that needs two calls or a computed comparison | `gh_api` makes one call and applies one `json_path` or `expect_contains` test — write such a check as a multi-line `command` body with `gh api` inline |
| GNU-only `stat -c %Y` / `date -d` in checkpoints | macOS `stat` is BSD — use `find -mtime` instead |
| LLM prompts that ask "is this okay?" | Non-deterministic; no rubric to anchor |
| Checkpoints that never fail on any real repo | Cosmetic; drop them |
