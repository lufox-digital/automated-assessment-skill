<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
<!-- SPDX-FileCopyrightText: Lufox Digital GmbH -->

# Verification Patterns for Checkpoints

Reusable checkpoint patterns that enforce "evidence before assertion" — i.e. no claim of pass/tested/verified without an artifact backing it.

## Why this exists

Sessions where an agent declares work "tested and verified" without actually running the tests are the single most expensive failure mode. The cost is a full extra PR cycle, plus lost trust. Cheap to prevent: require a checkable artifact — a CI run URL, a test output file, a lint report — and do not let the checkpoint pass without it.

## Runner compatibility

All patterns below use `type: command`. The scripted runner (`scripts/run-checkpoints.sh`) does run `type: gh_api` checkpoints: it makes one `gh api <endpoint>` call, with `{owner}`, `{repo}` and `{default_branch}` filled in from the local `origin` remote, and tests the response with one `json_path` (`jq -e`) or `expect_contains`. The patterns below need more than that (a second call, arithmetic on a timestamp), so they are multi-line `command` bodies with inline `gh api` calls. A multi-line body runs as a script, screened by `is_safe_script_text` rather than by the one-line allowlist. `gh api` resolves the `{owner}` and `{repo}` placeholders itself when executed inside a git repository, so no additional templating is needed.

Use portable Bash, Git and jq on Linux and macOS.

## Pattern 1: Repository heartbeat

MS-06 in the scaffold answers one question: did any workflow on any branch
finish green within 24 hours? Use it to monitor activity. A documentation
build on another revision satisfies it, so it never supports "this change was
tested", and it must not be listed in `require_pass`.

## Pattern 2: Evidence for a specific change

A validation claim names a candidate and a property: "the functional tests
pass for this commit". Evidence for it has to identify the same revision, the
same check and the same inputs, and show the result of that check. Two
opt-in checkpoints do this. Choose the one that fits where the check runs.

| Outcome | Meaning | Script exit |
|---|---|---|
| `pass` | the required check succeeded for exactly this candidate; for a CI attempt, its job and the whole run succeeded as well | 0 |
| `fail` | the required check ran for exactly this candidate and failed | 1 |
| `skip` | nothing was established: no run, a different revision, job or attempt, an unfinished, skipped, cancelled or ambiguous result, a required step that passed in a run that failed elsewhere, an unavailable tool or API | 77 |

An ordinary assessment reports `skip` as unmeasured coverage. When the result
is mandatory, list the ID in `require_pass` of the consuming harness: it turns
`skip`, `blocked` and a missing marker into incomplete verification (exit 2)
and a `fail` into a required failure (exit 1). Both stop the gate, and only the
second one reports a defect.

### From a selected CI attempt

Use this checkpoint to assess a claim about a commit whose CI run has finished,
for example "the candidate was tested" before a release. To block a merge,
require a CI job in the branch protection instead: the host then binds the
result to the head commit without a second check. GitHub counts a skipped job as
successful and matches a fixed name, so require a final job with a constant name
and `if: always()` that fails unless the result of the test job is `success`.
Its workflow must start for every pull request, without path or branch filters.

Commit the marker `.harness/validate-ci`. Adapt the workflow path, job name,
step name and input identity together. Then supply:

- `RUN_ID` and `ATTEMPT` of the finished run. Inside that run the check cannot
  pass, because the run is still in progress.
- `GH_TOKEN` with `actions: read` and `contents: read` only.
- As the project root, a clean checkout of the commit that GitHub reports as
  `head_sha` of the run. For a `pull_request` run that is the head of the pull
  request, not the merge commit. The selected workflow has to check out the same
  commit, or it tested something else.

Take the checkpoint file and the harness declaration from a source that the
candidate cannot change. The evidence is as reliable as the selected workflow:
whoever can edit its steps can make them succeed, so review changes to it. The
exit code of the checkpoint runner does not show a `skip`; for a required result
use the harness with `require_pass`, and make sure that its declaration file
exists, because without one the harness has nothing to check and exits 0.

```yaml
- id: AA-02
  type: command
  requires: .harness/validate-ci
  severity: error
  desc: "The selected CI attempt substantiates the candidate test claim"
  pattern: |
    set -u
    revision=$(git rev-parse --verify HEAD) || exit 77
    inputs=$(git rev-parse --verify HEAD:composer.lock) || exit 77
    changes=$(git status --porcelain --untracked-files=normal) || exit 77
    [[ -z $changes ]] || exit 77
    [[ ${RUN_ID:-} =~ ^[1-9][0-9]*$ && ${ATTEMPT:-} =~ ^[1-9][0-9]*$ ]] || exit 77
    api="repos/{owner}/{repo}/actions/runs/$RUN_ID/attempts/$ATTEMPT"
    run=$(gh api "$api") || exit 77
    jobs=$(gh api "$api/jobs?per_page=100") || exit 77
    verdict=$(printf '%s\n%s\n' "$run" "$jobs" | jq -rs --argjson id "$RUN_ID" \
      --argjson attempt "$ATTEMPT" --arg sha "$revision" \
      --arg job "tests / PHP 8.4 / sqlite / $inputs" '
      def passed: .status == "completed" and .conclusion == "success";
      .[0] as $run | .[1] as $page |
      [$page.jobs[] | select(.name == $job)] as $named |
      [$named[].steps[]? | select(.name == "Run functional tests")] as $steps |
      if ($run | .id == $id and .run_attempt == $attempt and .head_sha == $sha
          and .path == ".github/workflows/ci.yml")
        and $page.total_count == ($page.jobs | length)
        and ($named | length == 1 and (.[0] | .run_id == $id
          and .run_attempt == $attempt and .head_sha == $sha))
        and ($steps | length) == 1
      then
        if $steps[0].status == "completed" and $steps[0].conclusion == "failure"
        then "fail"
        elif all($run, $named[0], $steps[0]; passed) then "pass"
        else "incomplete" end
      else "incomplete" end') || exit 77
    case "$verdict" in
      pass) exit 0 ;;
      fail) exit 1 ;;
      *) exit 77 ;;
    esac
```

This example assumes a protected workflow that tests its head SHA, computes
the Git blob ID of composer.lock for the job name and runs the required
step without continue-on-error. A run with more than 100 jobs is `skip`,
because the job list is then incomplete. Bind external inputs such as policy versions
in the same way. An old matching run remains valid: add an age limit only when
the claim itself is about freshness.

### By executing the check again

This checkpoint executes the code of the candidate. Run it only where that code
may run, without secrets and without a token that can write.

Commit the marker `.harness/validate-local` together with `composer.lock` and the
PHPUnit configuration. Adapt the PHP version, the configuration file, the suite,
the test name and its class with the namespace. Write each backslash of the
class name twice, as in the example. A test of the same name in another class
does not count. Keep `vendor/` and the PHPUnit cache ignored so that the tree
stays clean. The check compares only the package versions in `vendor/` with the
lock file. It sees neither an edited file in `vendor/` nor an outdated
autoloader, so run it in a clean checkout after a fresh `composer install`.

```yaml
- id: AA-06
  type: command
  requires: .harness/validate-local
  severity: error
  desc: "The named suite passes when it is executed on the candidate"
  pattern: |
    set -u
    config=phpunit.xml.dist
    changes=$(git status --porcelain --untracked-files=normal) || exit 77
    [[ -z $changes ]] || exit 77
    git ls-files --error-unmatch composer.lock "$config" || exit 77
    php=$(php -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION;') || exit 77
    [[ $php == 8.4 ]] || exit 77
    installed=$(composer install --dry-run --no-scripts --no-interaction 2>&1) || exit 77
    [[ $installed == *"Nothing to install, update or remove"* ]] || exit 77
    report=$(mktemp) || exit 77
    events=$(mktemp) || exit 77
    trap 'rm -f "$report" "$events"' EXIT
    rc=0
    php vendor/bin/phpunit --configuration "$config" --testsuite functional \
      --fail-on-empty-test-suite --fail-on-risky \
      --log-junit "$report" --log-events-text "$events" || rc=$?
    if grep -Eq '<(failure|error)[ >]' "$report"; then exit 1; fi
    named='<testcase name="itKeepsTheContract(" | with data set | \()[^>]* class="Acme\\Tests\\Functional\\ContractTest"'
    grep -Eq "$named" "$report" || exit 77
    [[ -s $events ]] || exit 77
    skipped=no
    if grep -Eq '^Test (Suite )?(Skipped|Marked Incomplete) ' "$events"; then skipped=yes; fi
    case $rc in
      0) [[ $skipped == no ]] || exit 77 ;;
      1|2)
        if [[ $skipped == yes ]] &&
          grep -Eq 'failOn(Skipped|Incomplete|AllIssues)="true"' "$config"; then exit 77; fi
        exit 1 ;;
      *) exit 77 ;;
    esac
```

The report goes to a new temporary file, so a report that was copied or touched
in the project is never read. A failed assertion or an uncaught error in any
test of the suite is `fail`, and so is a suite that PHPUnit fails for a risky
test, a warning or a deprecation. A crash without a report, a run without the
named test and a skipped or incomplete test in an otherwise successful suite are
`skip`. Skipped tests are read from PHPUnit's event log, because the report has no
entry for a class that is skipped as a whole; the option needs PHPUnit 10 or
later. Do not add `--fail-on-skipped` or `--fail-on-incomplete`: PHPUnit then
exits 1 for a skipped test as for a failed suite. A configuration that sets
`failOnSkipped`, `failOnIncomplete` or `failOnAllIssues` has the same effect, so
with one of them a skipped test always makes the result `skip` unless the report
holds a failure or an error. An error can also come
from the environment, such as a database that is down. The runner shows neither
the test output nor the report, so run the PHPUnit command from the checkpoint
by hand before calling a `fail` a defect. Other ignored files that the tests read, such as
`.env`, are not covered; compare them as well when the result depends on them.
To keep the report, store it together with its run, revision, inputs and
environment.

### Migrating from the recency checks

Skills that copied an earlier scaffold may carry a "green run within 24 hours"
check and a "test report modified within a day" check (MS-06 and MS-07 there).

1. Keep the first one only as a heartbeat: severity `info`, a description that
   says so, and no `require_pass`.
2. Delete the report-age check. Replace it with one of the two checkpoints
   above, under the next free ID of the skill, and commit its marker in each
   project that makes the claim. Remove the old ID from every `require_pass`
   list, because a missing ID is reported as missing evidence. List the new ID
   only where its inputs exist: a job without a finished run to select always
   reports the CI checkpoint as incomplete.
3. Run it with automated-assessment newer than 2.21.2. An older runner reports
   exit 77 as `fail`: the gate stays closed, but incomplete evidence then looks
   like a defect.
4. Copies of the 2.21.2 checkpoint `MS-07` report incomplete evidence as
   `fail` on every runner. Copy the current body again.

## Pattern 3: Release-Workflow Green Before Tag

For skill and plugin repos: the Release workflow run for the most recent tag must have completed successfully. Prevents the "tag before version-bump PR merged" class of bug from reaching users.

```yaml
- id: AA-03
  type: command
  pattern: |
    LATEST_TAG=$(git describe --tags --abbrev=0 2>/dev/null) || exit 77  # no tag to check
    STATUS=$(gh api "repos/{owner}/{repo}/actions/runs?head_sha=$(git rev-list -n1 "$LATEST_TAG")&per_page=100" \
      --jq '(.total_count > (.workflow_runs | length)) as $more | [.workflow_runs[] | select(.name == "Release")] | .[0]
        | if . then .conclusion // "unfinished" elif $more then "unread" else "missing" end') || exit 77
    case "$STATUS" in unfinished|unread) exit 77 ;; esac
    [ "$STATUS" = "success" ]
  severity: error
  desc: "Latest tag's Release workflow must be green"
```

Uses the tag's commit SHA (via `git rev-list -n1`) plus `gh api` with `{owner}/{repo}` placeholders, which `gh` resolves from the git remote. Exits `77` (skip) if the clone has no tag, while the run is unfinished, if the API is unavailable, or if the tag's commit has more than 100 runs and the newest 100 contain no Release run. The checkpoint runner exits `0` for a skip, so a gate that requires the green run lists the ID of this checkpoint in `require_pass` of the agent-harness declaration (effect: [Pattern 2](#pattern-2-evidence-for-a-specific-change); syntax: [Explicitly required checkpoint results](https://github.com/lufox-digital/agent-harness-skill/blob/main/skills/agent-harness/references/enforcement-mechanisms.md#explicitly-required-checkpoint-results)). It needs the tags and the full history: use `fetch-depth: 0` with `actions/checkout`.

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
part of agent-harness's `scripts/run-shipped-checkpoints.sh`, documented under
[Explicitly required checkpoint results](https://github.com/lufox-digital/agent-harness-skill/blob/main/skills/agent-harness/references/enforcement-mechanisms.md#explicitly-required-checkpoint-results).
This assessment skill's `run-checkpoints.sh`
does not consume `require_pass`; ordinary assessment semantics remain unchanged.
The harness consumer checks mechanical checkpoint results, so LLM-review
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
| `file_exists` or a modification time on a test report | Neither shows which inputs produced it or what the result was; `touch` satisfies both — use Pattern 2 |
| "Latest run is green" as proof that a change was tested | The run can belong to another revision or workflow — use Pattern 2 |
| Hardcoded `branch=main` in API queries | Breaks on repos with `master`/custom default |
| `type: gh_api` for a check that needs two calls or a computed comparison | `gh_api` makes one call and applies one `json_path` or `expect_contains` test — write such a check as a multi-line `command` body with `gh api` inline |
| GNU-only `stat -c %Y` / `date -d` in checkpoints | macOS `stat` is BSD — where a claim is about age, use `find -mtime` or `now` in jq |
| LLM prompts that ask "is this okay?" | Non-deterministic; no rubric to anchor |
| Checkpoints that never fail on any real repo | Cosmetic; drop them |
