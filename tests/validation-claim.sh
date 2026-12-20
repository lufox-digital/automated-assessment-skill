#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
skill="$root/skills/automated-assessment"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/project/.harness" "$tmp/bin"
cd "$tmp/project"
export GIT_CONFIG_GLOBAL=/dev/null
git init -q
touch .harness/validate-ci composer.lock
git add .
git -c user.name=test -c user.email=test@example.org commit -qm fixture
export RUN_ID=42 ATTEMPT=2
export PATH="$tmp/bin:$PATH"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$2" in
  */attempts/2) cat ../run ;;
  */attempts/2/jobs?per_page=100) cat ../jobs ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
printf 'version: 1\nskill_id: test\nmechanical:\n' > ../checks
sed -n '/^  - id: MS-07/,/^llm_reviews:/{ /^llm_reviews:/!p; }' "$skill/assets/skill-template/checkpoints.yaml" >> ../checks
jq -n --arg sha "$(git rev-parse HEAD)" '{
  id:42,run_attempt:2,head_sha:$sha,path:".github/workflows/ci.yml",
  status:"completed",conclusion:"success",updated_at:"2001-01-01T00:00:00Z"
}' > ../base
jq --arg lock "$(git rev-parse HEAD:composer.lock)" '{
  total_count:1,jobs:[. + {run_id:42,name:("tests / PHP 8.4 / sqlite / "+$lock),
  steps:[{name:"Run functional tests",status:"completed",conclusion:"success"}]}]
}' ../base > ../good
check() {
    jq "$2" ../base > ../run
    jq "$3" ../good > ../jobs
    rc=0
    bash "$skill/scripts/run-checkpoints.sh" --json ../checks . > ../result || rc=$?
    if [[ $rc != "$1" ]] || ! jq -e --arg status "$4" '.checkpoints | length == 1 and .[0].status == $status' ../result >/dev/null; then
        cat ../result
        exit 1
    fi
}
check 0 . . pass
echo junit.xml >> .git/info/exclude
touch junit.xml
check 0 . . pass
check 1 '.head_sha="other" | .updated_at=(now|todate)' . fail
check 1 '.path=".github/workflows/docs.yml"' . fail
check 1 '.run_attempt=1' . fail
check 1 . '.jobs[0].run_attempt=1' fail
check 1 . '.jobs[0].head_sha="old"' fail
check 1 . '.jobs[0].conclusion="failure"' fail
check 1 . '.jobs[0].name |= sub("sqlite";"mysql")' fail
for change in '.jobs=[] | .total_count=0' '.jobs[0].name="other"' '.jobs[0].status="in_progress"' \
    '.jobs[0].steps=[]' '.jobs[0].steps[0].conclusion="failure"' '.jobs[0].steps[0].conclusion="skipped"' \
    '.jobs += .jobs | .total_count=2' '.total_count=101'; do
    check 1 . "$change" fail
done
echo changed > composer.lock
check 1 . . fail
echo "Validation claim fixtures passed."
