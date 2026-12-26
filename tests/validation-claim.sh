#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
#
# Executes the scaffold's evidence checkpoints (MS-06, MS-07, MS-08) through
# the real runner against simulated GitHub and PHPUnit results. Each case names
# the outcome it must produce: pass, fail (the required check itself failed) or
# skip (the evidence does not establish anything about this candidate).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
skill="$root/skills/automated-assessment"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/project/.harness" "$tmp/bin"
cd "$tmp/project"
export GIT_CONFIG_GLOBAL=/dev/null
git init -q
touch .harness/validate-ci .harness/validate-local composer.lock phpunit.xml.dist
echo phpunit.xml > .gitignore
git add .
git -c user.name=test -c user.email=test@example.org commit -qm fixture
export RUN_ID=42 ATTEMPT=2
export PATH="$tmp/bin:$PATH"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
[[ -z "${GH_DOWN:-}" ]] || exit 1
case "$2" in
  */attempts/2) cat ../run ;;
  */attempts/2/jobs?per_page=100) cat ../jobs ;;
  *"runs?status=success&per_page=1") cat ../heartbeat ;;
  *"runs?head_sha="*"&per_page=100") jq -r "$4" ../release ;;
  *) exit 1 ;;
esac
STUB
# Stands in for PHP: reports a version, or "runs" PHPUnit by copying the
# prepared report and event log to the paths it is given. It refuses a call that
# leaves out one of the options that decide what runs and what counts, or that
# fails on a skipped test: exit code 1 would not show a failed suite.
cat > "$tmp/bin/php" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == -r ]]; then printf '%s' "${PHP_FIXTURE:-8.4}"; exit 0; fi
for option in '--configuration phpunit.xml.dist' '--testsuite functional' \
    --fail-on-empty-test-suite --fail-on-risky; do
    [[ " $* " == *" $option "* ]] || exit 64
done
[[ " $* " != *" --fail-on-skipped "* && " $* " != *" --fail-on-incomplete "* ]] || exit 64
while [[ $# -gt 0 ]]; do
    case $1 in
      --log-junit) [[ ! -f ../report ]] || cat ../report > "$2" ;;
      --log-events-text) cat ../events > "$2" ;;
    esac
    shift
done
exit "${SUITE_RC:-0}"
STUB
cat > "$tmp/bin/composer" <<'STUB'
#!/usr/bin/env bash
[[ "$*" == "install --dry-run --no-scripts --no-interaction" ]] || exit 64
echo "${COMPOSER_FIXTURE:-Nothing to install, update or remove}"
exit "${COMPOSER_RC:-0}"
STUB
chmod +x "$tmp/bin/gh" "$tmp/bin/php" "$tmp/bin/composer"
export TMPDIR="$tmp/scratch"
mkdir "$TMPDIR"

scaffold="$skill/assets/skill-template/checkpoints.yaml"
patterns="$skill/references/verification-patterns.md"
# One checkpoint of the scaffold, without the blank or comment lines after it.
entry() {
    awk -v id="$1" '
        /^  - id: / { on = ($3 == id) }
        /^(  #|[a-z_]+:|$)/ { on = 0 }
        on' "$scaffold"
}
for id in MS-06 MS-07 MS-08; do
    printf 'version: 1\nskill_id: test\nmechanical:\n' > "../$id"
    entry "$id" >> "../$id"
done

fail() {
    echo "FAIL: $1" >&2
    failed=1
}
failed=0
# outcome <case> <checkpoint> <expected status>
outcome() {
    local rc=0 want=0 got
    [[ $3 != fail ]] || want=1
    bash "$skill/scripts/run-checkpoints.sh" --json "../$2" . > ../result || rc=$?
    got=$(jq -r '.checkpoints | if length == 1 then .[0].status else "\(length) results" end' ../result)
    [[ $got == "$3" && $rc == "$want" ]] || fail "$1: expected $3 (exit $want), got $got (exit $rc)"
}

# --- MS-07: evidence from a selected CI attempt ---
jq -n --arg sha "$(git rev-parse HEAD)" '{
  id:42,run_attempt:2,head_sha:$sha,path:".github/workflows/ci.yml",
  status:"completed",conclusion:"success",updated_at:"2001-01-01T00:00:00Z"
}' > ../base
jq --arg lock "$(git rev-parse HEAD:composer.lock)" '{
  total_count:1,jobs:[. + {run_id:42,name:("tests / PHP 8.4 / sqlite / "+$lock),
  steps:[{name:"Run functional tests",status:"completed",conclusion:"success"}]}]
}' ../base > ../good
# ci <expected status> <run filter> <jobs filter>
ci() {
    jq "$2" ../base > ../run
    jq "$3" ../good > ../jobs
    outcome "CI: run $2, jobs $3" MS-07 "$1"
}
# The evidence is from 2001: age alone does not invalidate it.
ci pass . .
failed_step='.jobs[0].steps[0].conclusion="failure"'
ci fail . "$failed_step"
ci fail '.conclusion="failure"' "$failed_step | .jobs[0].conclusion=\"failure\""
# Recent success that belongs to something else.
ci skip '.head_sha="other" | .updated_at=(now|todate)' .
ci skip '.path=".github/workflows/docs.yml" | .updated_at=(now|todate)' .
ci skip '.id=41' .
ci skip '.run_attempt=1' .
for change in '.jobs[0].run_attempt=1' '.jobs[0].run_id=41' '.jobs[0].head_sha="old"' \
    '.jobs[0].name |= sub("sqlite";"mysql")' '.jobs[0].name="other"'; do
    ci skip . "$change"
    # A failure of another revision, attempt or job is no defect of this one.
    ci skip . "$change | $failed_step"
done
# Missing, incomplete, skipped or ambiguous results.
ci skip '.status="in_progress" | .conclusion=null' .
ci skip '.conclusion="failure"' .
for change in '.jobs=[] | .total_count=0' '.jobs[0].status="in_progress"' \
    '.jobs[0].conclusion="failure"' '.jobs[0].steps=[]' '.jobs[0].steps=null' \
    '.jobs[0].steps[0] |= (.status="in_progress" | .conclusion=null)' \
    '.jobs[0].steps[0].conclusion="skipped"' '.jobs[0].steps[0].conclusion="cancelled"' \
    '.jobs[0].steps += .jobs[0].steps' '.jobs += .jobs | .total_count=2' \
    '.jobs += [.jobs[0] | .steps=[]] | .total_count=2' '.total_count=101'; do
    ci skip . "$change"
done
# Each case below differs from this passing one in a single point.
ci pass . .
GH_DOWN=1 outcome "CI: API unavailable" MS-07 skip
RUN_ID='' outcome "CI: no run selected" MS-07 skip
RUN_ID=42.0 outcome "CI: malformed run number" MS-07 skip
# A large matrix: the job list exceeds the 128 KiB that Linux allows for one
# command-line argument.
many='.jobs += [range(90) | {name:"other \(.)",padding:("x" * 2000)}] | .total_count=91'
ci pass . "$many"
ci fail . "$many | $failed_step"
echo '<html>' > ../run
outcome "CI: malformed response" MS-07 skip

# --- MS-08: the suite is executed again ---
# PHPUnit's event log names every skipped test and class. The report has no
# element for a class that is skipped as a whole.
started='Test Runner Started'
echo "$started" > ../events
# suite <expected status> <report body> <exit code> [event]
suite() {
    rm -f ../report
    printf '%s\n' "$started" ${4:+"$4"} > ../events
    [[ -z $2 ]] || printf '<testsuites>%s</testsuites>\n' "$2" > ../report
    SUITE_RC=$3 outcome "suite: exit $3, report $2, event ${4:-none}" MS-08 "$1"
    echo "$started" > ../events
}
# The attributes as PHPUnit 10.5 to 13.5 write them.
at='file="/w/tests/ContractTest.php" line="5" class="Acme\Tests\Functional\ContractTest"'
case_ok="<testcase name=\"itKeepsTheContract\" $at classname=\"Acme.Tests.Functional.ContractTest\" assertions=\"1\" time=\"0.000370\"/>"
suite pass "$case_ok" 0
# Another class of the suite has a test of the same name.
suite skip "${case_ok//ContractTest/OtherTest}" 0
suite pass "${case_ok//ContractTest/OtherTest}$case_ok" 0
suite fail '<testcase name="itKeepsTheContract"><failure type="x">y</failure></testcase>' 1
suite skip '' 0
suite skip '' 255
suite skip '<testcase name="somethingElse"/>' 0
skipped='<testcase name="skippedSibling"><skipped/></testcase>'
suite skip '<testcase name="itKeepsTheContract"><skipped/></testcase>' 0 'Test Skipped (ATest::itKeepsTheContract)'
suite skip "$case_ok$skipped" 0 'Test Skipped (ATest::skippedSibling)'
suite skip "$case_ok$skipped" 0 'Test Marked Incomplete (ATest::skippedSibling)'
suite skip "$case_ok" 0 'Test Suite Skipped (BTest, no database)'
suite pass "$case_ok" 0 'Test Passed (ATest::itReportsTest Skipped (x))'
suite fail '<testcase name="itKeepsTheContract"><error type="x">y</error></testcase>' 2
suite fail "$case_ok"'<testcase name="another"><error type="x">y</error></testcase>' 2
provider="<testcase name=\"itKeepsTheContract with data set &quot;a &gt; b&quot;\" $at"
suite pass "$provider/>" 0
# The attributes Repeat and Retry of PHPUnit 13.3 add the run to the name.
repeated="${case_ok/itKeepsTheContract/itKeepsTheContract (repetition 1 of 2)}"
suite pass "$repeated${repeated/1 of 2/2 of 2}" 0
suite pass "${repeated/repetition 1/attempt 2}" 0
suite skip "${repeated//ContractTest/OtherTest}" 0
suite fail "$provider><failure type=\"x\">y</failure></testcase>" 1
suite skip "<testcase name=\"itKeepsTheContractElsewhere\" $at/>" 0
suite skip "<testcase name=\"itKeepsTheContractElsewhere\" $at/>${case_ok//ContractTest/OtherTest}" 0
suite skip "$case_ok" 255
# PHPUnit fails a suite for a deprecation, a warning or a risky test without
# writing an element for it.
suite fail "$case_ok" 1
suite fail "$case_ok$skipped" 1 'Test Skipped (ATest::skippedSibling)'
suite fail "$case_ok" 1 'Test Suite Skipped (BTest, no database)'
# With this configuration the exit code does not tell a skipped test from a
# failed suite.
for attribute in failOnSkipped failOnIncomplete failOnAllIssues; do
    echo "<phpunit $attribute=\"true\"/>" > phpunit.xml.dist
    git -c user.name=test -c user.email=test@example.org commit -qam "$attribute"
    suite skip "$case_ok$skipped" 1 'Test Skipped (ATest::skippedSibling)'
    suite skip "$case_ok" 1 'Test Suite Skipped (BTest, no database)'
    suite fail "$case_ok" 1
    git reset -q --hard HEAD~1
done
suite fail '<testcase name="somethingElse"><failure type="x">y</failure></testcase>' 1
printf '%s\n' "$case_ok" > ../report
: > ../events
outcome "suite: no event log" MS-08 skip
echo "$started" > ../events
PHP_FIXTURE=8.3 outcome "suite: other PHP version" MS-08 skip
COMPOSER_FIXTURE='Package operations: 1 install' outcome "suite: vendor differs from the lock file" MS-08 skip
COMPOSER_RC=2 outcome "suite: Composer cannot compare" MS-08 skip
for input in phpunit.xml.dist composer.lock; do
    git rm -q --cached "$input"
    echo "$input" >> .git/info/exclude
    git -c user.name=test -c user.email=test@example.org commit -qm "ignore $input"
    outcome "suite: $input is not committed" MS-08 skip
    git reset -q --hard HEAD~1
    git update-index -q --refresh
done
[[ -z $(ls "$TMPDIR") ]] || fail "temporary files are left behind"

# --- A copied report or a written claim is not evidence ---
printf 'junit.xml\nVERIFIED.md\n' >> .git/info/exclude
printf '<testsuites>%s</testsuites>\n' "$case_ok" > junit.xml
echo 'All tests passed. Verified.' > VERIFIED.md
rm -f ../report
SUITE_RC=255 outcome "suite: old report beside a crash" MS-08 skip
GH_DOWN=1 outcome "CI: old report beside an outage" MS-07 skip

# --- Neither checkpoint applies to a tree the evidence does not describe ---
cp ../base ../run
cp ../good ../jobs
printf '%s\n' "$case_ok" > ../report
outcome "CI: clean tree" MS-07 pass
outcome "suite: clean tree" MS-08 pass
touch untracked.php
outcome "CI: untracked file" MS-07 skip
outcome "suite: untracked file" MS-08 skip
rm untracked.php
echo changed > composer.lock
outcome "CI: modified tree" MS-07 skip
outcome "suite: modified tree" MS-08 skip
git -c user.name=test -c user.email=test@example.org commit -qam 'change the lock file'
jq --arg sha "$(git rev-parse HEAD)" '.head_sha=$sha' ../base > ../run
jq --arg sha "$(git rev-parse HEAD)" '.jobs[0].head_sha=$sha' ../good > ../jobs
outcome "CI: job ran with the previous lock file" MS-07 skip
git rm -q composer.lock
git -c user.name=test -c user.email=test@example.org commit -qm 'remove the lock file'
outcome "CI: no lock file" MS-07 skip
git rm -q .harness/validate-ci .harness/validate-local
git -c user.name=test -c user.email=test@example.org commit -qm 'opt out'
outcome "CI: not opted in" MS-07 "0 results"
outcome "suite: not opted in" MS-08 "0 results"

# --- MS-06: repository activity ---
heartbeat() {
    jq -n "{workflow_runs:$2}" > ../heartbeat
    outcome "heartbeat: $2" MS-06 "$1"
}
heartbeat pass '[{updated_at:(now|todate)}]'
heartbeat fail '[{updated_at:"2001-01-01T00:00:00Z"}]'
heartbeat fail '[]'
GH_DOWN=1 outcome "heartbeat: API unavailable" MS-06 skip

# --- AA-03: release workflow of the latest tag ---
printf 'version: 1\nskill_id: test\nmechanical:\n' > ../AA-03
awk '/^- id: / { on = ($3 == "AA-03") } /^```/ { on = 0 } on' "$patterns" | sed 's/^/  /' >> ../AA-03
git tag v1
# release <expected status> <workflow runs> [total count]
release() {
    jq -n "{workflow_runs:$2} | .total_count = ${3:-(.workflow_runs | length)}" > ../release
    outcome "release: $2, total ${3:-complete}" AA-03 "$1"
}
release pass '[{name:"Release",conclusion:"success"}]'
release fail '[{name:"Release",conclusion:"failure"}]'
release fail '[{name:"Docs",conclusion:"success"}]'
release skip '[{name:"Release",conclusion:null}]'
# The list is longer than the page that was read.
release skip '[{name:"Docs",conclusion:"success"}]' 101
release pass '[{name:"Release",conclusion:"success"}]' 101
release fail '[{name:"Release",conclusion:"failure"}]' 101
GH_DOWN=1 outcome "release: API unavailable" AA-03 skip
git tag -d v1 > /dev/null
outcome "release: no tag in this clone" AA-03 skip

# --- The reference shows the checkpoints that are tested here ---
for pair in MS-07:AA-02 MS-08:AA-06; do
    entry "${pair%:*}" | sed -e 's/^  //' -e "s/${pair%:*}/${pair#*:}/" > ../shipped
    awk -v id="${pair#*:}" '/^- id: / { on = ($3 == id) } /^```/ { on = 0 } on' "$patterns" > ../documented
    if [[ ! -s ../shipped ]] || ! diff ../shipped ../documented; then
        fail "$pair differs between scaffold and reference"
    fi
done

[[ $failed == 0 ]] || exit 1
echo "Validation claim fixtures passed."
