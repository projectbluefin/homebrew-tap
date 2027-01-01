#!/usr/bin/env bash
# Runs the steps of ci-alert.yml that write and close the alert issue against a stub `gh`, checks that
# failed auto-merge runs are watched, and runs the step of auto-merge-bumps.yml that decides what may
# merge (here because the bump-only-gate job does not check out the workflows):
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
  "issue view")
    case "$*" in
      *"state,body"*) jq -n --arg state "$STATE" --rawfile body "$BODY" '{state: $state, body: $body}' ;;
      *) echo OPEN ;;
    esac ;;
  "issue reopen") ;;
  "issue create"|"issue edit")
    while [ "$1" != "--body" ]; do shift; done
    printf '%s' "$2" >"$BODY" ;;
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

# A failed bump auto-merge must raise an alert.
merge=$(yq -r .name .github/workflows/auto-merge-bumps.yml)
[ "$(MERGE="$merge" yq -r '.on.workflow_run.workflows | contains([strenv(MERGE)])' "$workflow")" = true ] ||
  fail "$merge is not watched"
write_alert() { # workflow existing-issue state run-id
  PATH="$tmp:$PATH" BODY="$tmp/body" WORKFLOW="$1" EXISTING="$2" STATE="$3" \
    RUN_ID="$4" RUN_URL="https://example.invalid/runs/$4" BRANCH=main COMMIT="sha-$4" \
    FAILURES="- failed job $4" bash -c "$alert" || fail "writing alert for run $4"
}

alert=$(yq -r '.jobs.alert.steps[] | select(.name == "Create or reopen alert issue") | .run' "$workflow")
# shellcheck disable=SC2016 # GitHub expression, matched literally
alert=${alert//'${{ github.repository }}'/example/tap}

write_alert "$merge" "" "" 101
write_alert "$merge" 7 OPEN 102
for id in 101 102; do
  grep -Fq "](https://example.invalid/runs/$id)" "$tmp/body" || fail "missing link to run $id"
  grep -Fq "failed job $id" "$tmp/body" || fail "missing failed job for run $id"
done
grep -Fq "Close this issue manually" "$tmp/body" || fail "missing manual closure instructions"

write_alert "$merge" 7 CLOSED 103
grep -Fq "runs/103" "$tmp/body" || fail "missing reopened alert"
if grep -Fq "runs/102" "$tmp/body"; then fail "reopened alert kept old failures"; fi

# shellcheck disable=SC2016 # Literal Markdown backticks
printf '## CI alert: %s failed on `main`\n\nold run link\n\nThis issue is automatically reopened when the build fails again.\n' "$merge" >"$tmp/body"
write_alert "$merge" 7 OPEN 104
grep -Fq "old run link" "$tmp/body" || fail "lost the previous alert during upgrade"
grep -Fq "Close this issue manually" "$tmp/body" || fail "missing updated closure instructions"

write_alert "brew bump" 7 OPEN 105
if grep -Fq "runs/104" "$tmp/body"; then fail "brew bump kept old failures"; fi

# Its runs arrive as workflow_run events. A green one handles a different PR, so it must not reach
# the close step.
condition=$(yq -r .jobs.alert.if "$workflow" | tr -s '[:space:]' ' ')
clause="(github.event.workflow_run.event == 'workflow_run' && github.event.workflow_run.name == '$merge' && github.event.workflow_run.conclusion != 'success')"
[[ "$condition" == *"$clause"* ]] || fail "$merge failures are filtered out, or green runs are let through"

# The merge job trusts only what the qualify step writes. bump-only_test.sh covers the diff rules;
# this checks that the step calls that gate and refuses everything else it should.
qualify=$(yq -r '.jobs.qualify.steps[] | select(.id == "check") | .run' .github/workflows/auto-merge-bumps.yml)
mkdir "$tmp/qualify"
cat >"$tmp/qualify/gh" <<'STUB'
#!/bin/sh
case "$1 $2" in
  "pr list")
    while [ "$1" != "--jq" ]; do shift; done
    printf '%s' "$PRS" | jq -c "$2" ;;
  "api --paginate") printf '%s' "$FILES"; exit "$FILES_EXIT" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$tmp/qualify/gh"

qualifies() { # expected(true/false) name pr-overrides files-json [files-exit]
  local prs
  prs=$(jq -n --argjson o "$3" '[{number: 7, headRefOid: "sha", isDraft: false, labels: [],
    author: {login: "app/mergeraptor"}} + $o]')
  : >"$tmp/output"
  PATH="$tmp/qualify:$PATH" PRS="$prs" FILES="$4" FILES_EXIT="${5:-0}" HEAD_SHA=sha REPO=example/tap \
    GITHUB_OUTPUT="$tmp/output" bash -euo pipefail -c "$qualify" >/dev/null ||
    fail "$2: qualify step exited non-zero"
  [ "$(cat "$tmp/output")" = "qualified=$1" ] ||
    fail "$2: expected qualified=$1, got \"$(cat "$tmp/output")\""
}
bump=$(jq -n --arg old "$(printf 'a%.0s' {1..64})" --arg new "$(printf 'b%.0s' {1..64})" \
  '[{filename: "Casks/x.rb", status: "modified", patch:
    "@@ -1,2 +1,2 @@\n-  version \"1.0\"\n-  sha256 \"\($old)\"\n+  version \"1.1\"\n+  sha256 \"\($new)\""}]')
workflow_edit='[{"filename": ".github/workflows/tests.yml", "status": "modified", "patch": "@@ -1 +1 @@\n-old\n+new"}]'

qualifies true "mergeraptor bump" '{}' "$bump"
qualifies false "mergeraptor pull request that edits a workflow" '{}' "$workflow_edit"
qualifies false "changed files not read in full" '{}' "$bump" 1
qualifies false "author other than mergeraptor" '{"author": {"login": "someone"}}' "$bump"
qualifies false "draft" '{"isDraft": true}' "$bump"
qualifies false "other head commit" '{"headRefOid": "other"}' "$bump"
qualifies false "hold label" '{"labels": [{"name": "hold"}]}' "$bump"
qualifies false "do-not-merge label" '{"labels": [{"name": "do-not-merge/work-in-progress"}]}' "$bump"

[ "$fails" -eq 0 ] && echo "ci-alert-close: all checks passed"
exit "$fails"
