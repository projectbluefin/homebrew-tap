#!/usr/bin/env bash
# Prints the space-separated names of Formula/*.rb files to build and test.
# Compares BASE..HEAD, where BASE comes from an explicit first argument or
# from GitHub Actions event env vars (EVENT_NAME, MERGE_GROUP_BASE, PUSH_BEFORE),
# falling back to HEAD^1. When tests.yml or this script itself changed (or no
# base commit exists), prints every tracked formula in Formula/*.rb.
set -euo pipefail

all_formulae() {
  git ls-files 'Formula/*.rb'
}

format_names() {
  sed -n 's|^Formula/\([^/]*\)\.rb$|\1|p' | LC_ALL=C sort -u | paste -sd ' ' -
}

is_commit() {
  local ref=$1
  [ -n "$ref" ] && [ "$ref" != "0000000000000000000000000000000000000000" ] &&
    git rev-parse --verify --quiet "${ref}^{commit}" >/dev/null
}

candidate="${1:-}"
if [ -z "$candidate" ]; then
  case "${EVENT_NAME:-}" in
    merge_group) candidate="${MERGE_GROUP_BASE:-}" ;;
    push) candidate="${PUSH_BEFORE:-}" ;;
    *) candidate="HEAD^1" ;;
  esac
fi

if is_commit "$candidate"; then
  base="$candidate"
elif is_commit "HEAD^1"; then
  base="HEAD^1"
else
  all_formulae | format_names
  exit 0
fi

changed="$(git diff --name-only --diff-filter=ACMRT "$base" HEAD)"
if grep -qxF .github/workflows/tests.yml <<<"$changed" ||
   grep -qxF .github/scripts/changed-formulae.sh <<<"$changed"; then
  files="$(all_formulae)"
else
  files="$(git diff --name-only --diff-filter=ACMRT "$base" HEAD -- 'Formula/*.rb')"
fi

format_names <<<"$files"
