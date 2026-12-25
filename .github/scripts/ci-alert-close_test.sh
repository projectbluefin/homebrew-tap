#!/usr/bin/env bash
# Runs the step of ci-alert.yml that closes the alert issue against a stub `gh`:
# `.github/scripts/ci-alert-close_test.sh`.
set -euo pipefail
cd "$(dirname "$0")/../.."

fails=0
fail() { echo "FAIL: $1"; fails=$((fails + 1)); }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

step='.jobs.alert.steps[] | select(.name == "Close alert issue once main is green")'
workflow=.github/workflows/ci-alert.yml

# shellcheck disable=SC2016 # GitHub expressions, matched literally
{
  [ "$(yq -r "$step | .env.RUN_EVENT" "$workflow")" = '${{ github.event.workflow_run.event }}' ] ||
    fail "RUN_EVENT does not come from the triggering run"
  script=$(yq -r "$step | .run" "$workflow")
  # GitHub substitutes this expression before bash sees the script.
  script=${script//'${{ github.repository }}'/example/tap}
}

cat >"$tmp/gh" <<'STUB'
#!/bin/sh
case "$1 $2" in
  "api repos/example/tap/commits/main") echo head-sha ;;
  "issue view") echo OPEN ;;
  "issue close") echo "$3" >>"$CLOSE_LOG" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$tmp/gh"

check() { # event run-sha expected-closed-issue
  : >"$tmp/closed"
  PATH="$tmp:$PATH" CLOSE_LOG="$tmp/closed" EXISTING=7 WORKFLOW="brew bump" \
    RUN_URL=https://example.invalid/run RUN_EVENT="$1" RUN_SHA="$2" \
    bash -c "$script" || fail "$1 run of $2: close step exited non-zero"
  [ "$(cat "$tmp/closed")" = "$3" ] ||
    fail "$1 run of $2: expected closed issue \"$3\", got \"$(cat "$tmp/closed")\""
}

check schedule old-sha 7
check push old-sha ""
check push head-sha 7

[ "$fails" -eq 0 ] && echo "ci-alert-close: all checks passed"
exit "$fails"
