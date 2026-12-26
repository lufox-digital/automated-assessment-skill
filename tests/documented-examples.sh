#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
#
# The checkpoint templates and the discovery block in references/ are copied by
# readers. This test takes them out of the documents and runs them.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL="$(cd "$HERE/.." && pwd)/skills/automated-assessment"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail=0
check() { # check <name> <expected> <actual>
    local name="$1" expected="$2" actual="$3"
    if [[ "$expected" = "$actual" ]]; then
        echo "  ok   $name"
    else
        echo "  FAIL $name: expected '$expected', got '$actual'"
        fail=1
    fi
}

# fenced <file> <language> <text>: the fenced block of that language holding text
fenced() {
    local file="$1" lang="$2" text="$3"
    awk -v lang="$lang" -v text="$text" '
        $0 == "```" lang { collecting = 1; body = ""; next }
        /^```$/ && collecting { collecting = 0; if (index(body, text)) { printf "%s", body; exit } next }
        collecting { body = body $0 "\n" }
    ' "$file"
}

echo "pre-push templates (checkpoint-coverage-requirements.md)"
f="$WORK/pre-push.yaml"
{
    printf 'version: 1\nskill_id: demo\n\nmechanical:\n'
    fenced "$SKILL/references/checkpoint-coverage-requirements.md" yaml 'id: PP-01' | sed 's/^/  /'
} > "$f"
check "four templates are found" 4 "$(grep -c 'id: PP-0' "$f")"
bash "$SKILL/scripts/validate-checkpoints.sh" "$f" > "$WORK/out" 2>&1
check "the validator accepts them" 0 $?
# Without --no-interaction PHP-CS-Fixer writes a configuration file into a
# project that has none; Rector does the same without --config. Without
# --dry-run both change the code.
check "PHP-CS-Fixer writes nothing" 1 "$(grep -c 'php-cs-fixer fix .*--dry-run.*--no-interaction' "$f")"
check "Rector writes nothing" 1 "$(grep -c 'rector process .*--dry-run.*--config rector.php' "$f")"

# outcomes <project>: the status of every checkpoint, in file order
outcomes() {
    local project="$1"
    bash "$SKILL/scripts/run-checkpoints.sh" --json "$f" "$project" 2>/dev/null | jq -r '[.checkpoints[].status] | join(" ")'
}
mkdir -p "$WORK/none" "$WORK/green/vendor/bin" "$WORK/red/vendor/bin"
for tool in phpstan phpunit php-cs-fixer rector; do
    printf '#!/bin/sh\necho done\n' > "$WORK/green/vendor/bin/$tool"
    printf '#!/bin/sh\necho findings\nexit 1\n' > "$WORK/red/vendor/bin/$tool"
done
chmod +x "$WORK"/{green,red}/vendor/bin/*
check "a project without the tools skips them" "skip skip skip skip" "$(outcomes "$WORK/none")"
check "tools that succeed pass" "pass pass pass pass" "$(outcomes "$WORK/green")"
check "tools that fail are findings" "fail fail fail fail" "$(outcomes "$WORK/red")"

echo "discovery block (checkpoint-workflow.md)"
fenced "$SKILL/references/checkpoint-workflow.md" bash '# Find all skills with checkpoints' > "$WORK/discover.sh"
check "the block is found" yes "$([[ -s "$WORK/discover.sh" ]] && echo yes || echo no)"
home="$WORK/home"
cache="$home/.claude/plugins/cache/market/demo"
skill() { # skill <directory> [checkpoints key]
    local dir="$1" override="${2:-}"
    mkdir -p "$dir"
    printf -- '---\nname: x\n%s---\n' "${override:+checkpoints: $override
}" > "$dir/SKILL.md"
}
skill "$cache/1.0.0/skills/one" && : > "$cache/1.0.0/skills/one/checkpoints.yaml"
skill "$cache/2.0.0/skills/one" && : > "$cache/2.0.0/skills/one/checkpoints.yaml"
skill "$cache/2.0.0/skills/moved" rules/checks.yaml
skill "$cache/2.0.0/skills/quoted" '"rules/quoted.yaml"  # why'
skill "$cache/2.0.0/skills/crlf" rules/crlf.yaml && sed -i.bak "s/\$/$(printf '\r')/" "$cache/2.0.0/skills/crlf/SKILL.md"
skill "$cache/2.0.0/skills/without" && printf 'checkpoints: are named in the body\n' >> "$cache/2.0.0/skills/without/SKILL.md"
local="$home/.claude/plugins/cache/market/local"
skill "$local/1.0.0/skills/three" && : > "$local/1.0.0/skills/three/checkpoints.yaml"
skill "$local/2.0.0/skills/three" && : > "$local/2.0.0/skills/three/checkpoints.yaml"
skill "$home/.claude/skills/own" && : > "$home/.claude/skills/own/checkpoints.yaml"
skill "$home/.claude/skills/plugin/skills/two" && : > "$home/.claude/skills/plugin/skills/two/checkpoints.yaml"
skill "$home/.claude/skills/plugin/skills/zero"
backslash="$home/.claude/plugins/cache/market/back\\new/1.0.0"
skill "$backslash/skills/four" && : > "$backslash/skills/four/checkpoints.yaml"
jq -n --arg back "$backslash" --arg path "$cache/2.0.0" --arg local "$local" --arg project "$WORK/none" '{version: 2, plugins: {
        "demo@market": [{scope: "user", installPath: $path}],
        "back@market": [{scope: "user", installPath: $back}],
        "local@market": [
            {scope: "project", projectPath: $project, installPath: ($local + "/1.0.0")},
            {scope: "project", projectPath: "/elsewhere", installPath: ($local + "/2.0.0")}
        ]}}' \
    > "$home/.claude/plugins/installed_plugins.json"
want="$cache/2.0.0/skills/crlf/rules/crlf.yaml
$cache/2.0.0/skills/moved/rules/checks.yaml
$cache/2.0.0/skills/one/checkpoints.yaml
$cache/2.0.0/skills/quoted/rules/quoted.yaml
$local/1.0.0/skills/three/checkpoints.yaml
$backslash/skills/four/checkpoints.yaml
$home/.claude/skills/own/checkpoints.yaml
$home/.claude/skills/plugin/skills/two/checkpoints.yaml"
# discover <project>: the files the block lists; its messages are in $WORK/err
discover() {
    local project="$1"
    (cd "$project" && HOME="$home" bash "$WORK/discover.sh" 2>"$WORK/err") | sed 's/^Found: //' | sort
}
check "it lists the installed version for this project, an override and personal skills" "$(sort <<<"$want")" "$(discover "$WORK/none")"
check "a readable registry causes no message" "" "$(cat "$WORK/err")"
(cd "$WORK/none" && HOME="$home" bash "$WORK/discover.sh" >/dev/null 2>&1)
check "a last skill without checkpoints is no error" 0 $?
ln -s none "$WORK/link"
check "a project opened through a symlink is the same project" "$(sort <<<"$want")" "$(discover "$WORK/link")"
registry="$home/.claude/plugins/installed_plugins.json"
personal="$(grep "$home/.claude/skills/" <<<"$want" | sort)"
printf '{"version": 2, "plugins": {' > "$registry"
check "a malformed registry leaves the personal skills" "$personal" "$(discover "$WORK/none")"
check "a malformed registry is reported" yes "$(grep -qF "ERROR: cannot read $registry" "$WORK/err" && echo yes || echo no)"
: > "$registry"
check "an empty registry leaves the personal skills" "$personal" "$(discover "$WORK/none")"
check "an empty registry is reported" yes "$(grep -qF "ERROR: cannot read $registry" "$WORK/err" && echo yes || echo no)"
echo '{"version": 2, "plugins": {}} garbage' > "$registry"
check "a registry with text after the document leaves the personal skills" "$personal" "$(discover "$WORK/none")"
check "a registry with text after the document is reported" yes "$(grep -qF "ERROR: cannot read $registry" "$WORK/err" && echo yes || echo no)"
echo '{"version": 2, "plugins": {}}' > "$registry"
check "a registry without plugins leaves the personal skills" "$personal" "$(discover "$WORK/none")"
check "a registry without plugins is no error" "" "$(cat "$WORK/err")"
rm "$registry"
check "a missing registry leaves the personal skills" "$personal" "$(discover "$WORK/none")"
check "a missing registry is no error" "" "$(cat "$WORK/err")"

exit "$fail"
