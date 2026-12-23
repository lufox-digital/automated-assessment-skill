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
    if [[ "$2" = "$3" ]]; then
        echo "  ok   $1"
    else
        echo "  FAIL $1: expected '$2', got '$3'"
        fail=1
    fi
}

# fenced <file> <language> <text>: the fenced block of that language holding text
fenced() {
    awk -v lang="$2" -v text="$3" '
        $0 == "```" lang { collecting = 1; body = ""; next }
        /^```$/ && collecting { collecting = 0; if (index(body, text)) { printf "%s", body; exit } next }
        collecting { body = body $0 "\n" }
    ' "$1"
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
    bash "$SKILL/scripts/run-checkpoints.sh" --json "$f" "$1" 2>/dev/null | jq -r '[.checkpoints[].status] | join(" ")'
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

exit "$fail"
