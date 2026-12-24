#!/usr/bin/env bash
# Self-check for changed-formulae.sh: run `.github/scripts/changed-formulae_test.sh`.
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/changed-formulae.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fails=0
check() { # expected name repo_dir [env_and_cmd...]
  local expected=$1 name=$2 dir=$3
  shift 3
  local got
  got="$(cd "$dir" && env "$@" "$script")"
  if [ "$got" != "$expected" ]; then
    echo "FAIL: $name: expected '$expected', got '$got'"
    fails=$((fails + 1))
  fi
}

init_repo() {
  local dir=$1
  mkdir -p "$dir/.github/workflows" "$dir/.github/scripts" "$dir/Formula" "$dir/Casks"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.name test
  git -C "$dir" config user.email test@example.com
  printf 'formula gnomad\n' >"$dir/Formula/gnomad.rb"
  printf 'formula tinty\n' >"$dir/Formula/tinty.rb"
  printf 'cask chairlift\n' >"$dir/Casks/chairlift.rb"
  printf 'name: tests\n' >"$dir/.github/workflows/tests.yml"
  printf '#!/usr/bin/env bash\n' >"$dir/.github/scripts/changed-formulae.sh"
  printf '# README\n' >"$dir/README.md"
  git -C "$dir" add .
  git -C "$dir" commit -q -m 'initial'
}

# 1. Single-commit repo (no HEAD^1): builds all tracked formulae.
r="$tmp/orphan"
init_repo "$r"
check "gnomad tinty" "initial commit builds all formulae" "$r" EVENT_NAME=push PUSH_BEFORE=0000000000000000000000000000000000000000

# 2. Unrelated change (cask + README): builds nothing.
r="$tmp/unrelated"
init_repo "$r"
printf 'updated\n' >>"$r/Casks/chairlift.rb"
printf 'updated\n' >>"$r/README.md"
git -C "$r" commit -qam 'update cask and readme'
check "" "cask and readme change builds nothing" "$r" EVENT_NAME=pull_request

# 3. Single formula modified: builds only that formula.
r="$tmp/one-formula"
init_repo "$r"
printf '# v2\n' >>"$r/Formula/tinty.rb"
git -C "$r" commit -qam 'bump tinty'
check "tinty" "single modified formula" "$r" EVENT_NAME=pull_request

# 4. New formula added alongside unrelated file: builds only the new formula.
r="$tmp/add-formula"
init_repo "$r"
printf 'formula extra\n' >"$r/Formula/extra.rb"
printf 'note\n' >>"$r/README.md"
git -C "$r" add .
git -C "$r" commit -qm 'add extra formula'
check "extra" "newly added formula" "$r" EVENT_NAME=pull_request

# 5. Deleted formula: does not attempt to build the deleted file.
r="$tmp/delete-formula"
init_repo "$r"
git -C "$r" rm -q Formula/gnomad.rb
git -C "$r" commit -qm 'remove gnomad'
check "" "deleted formula builds nothing" "$r" EVENT_NAME=pull_request

# 6. Renamed formula: builds the new name.
r="$tmp/rename-formula"
init_repo "$r"
git -C "$r" mv Formula/tinty.rb Formula/tinty-ng.rb
git -C "$r" commit -qm 'rename tinty'
check "tinty-ng" "renamed formula uses new name" "$r" EVENT_NAME=pull_request

# 7. tests.yml changed: builds every tracked formula.
r="$tmp/tests-yml"
init_repo "$r"
printf '# comment\n' >>"$r/.github/workflows/tests.yml"
git -C "$r" commit -qam 'edit tests.yml'
check "gnomad tinty" "tests.yml change builds all formulae" "$r" EVENT_NAME=pull_request

# 8. changed-formulae.sh itself changed: builds every tracked formula.
r="$tmp/script-changed"
init_repo "$r"
printf '# comment\n' >>"$r/.github/scripts/changed-formulae.sh"
git -C "$r" commit -qam 'edit selector script'
check "gnomad tinty" "selector script change builds all formulae" "$r" EVENT_NAME=pull_request

# 9. Multi-commit PR merge commit: HEAD^1 is base, sees formula changed in earlier PR commit.
r="$tmp/pr-merge"
init_repo "$r"
git -C "$r" checkout -qb feature
printf '# v2\n' >>"$r/Formula/gnomad.rb"
git -C "$r" commit -qam 'bump gnomad'
printf 'docs\n' >>"$r/README.md"
git -C "$r" commit -qam 'update docs'
git -C "$r" checkout -q main
git -C "$r" merge --no-ff -q feature -m 'Merge PR'
check "gnomad" "multi-commit PR merge commit detects formula" "$r" EVENT_NAME=pull_request

# 10. Multi-commit merge_group: uses MERGE_GROUP_BASE rather than only HEAD^1.
r="$tmp/merge-group"
init_repo "$r"
base="$(git -C "$r" rev-parse HEAD)"
printf '# v2\n' >>"$r/Formula/tinty.rb"
git -C "$r" commit -qam 'PR 1: bump tinty'
printf 'docs\n' >>"$r/README.md"
git -C "$r" commit -qam 'PR 2: update docs'
check "tinty" "multi-commit merge_group uses MERGE_GROUP_BASE" "$r" EVENT_NAME=merge_group "MERGE_GROUP_BASE=$base"

# 11. Multi-commit push: uses PUSH_BEFORE rather than only HEAD^1.
r="$tmp/push-multi"
init_repo "$r"
before="$(git -C "$r" rev-parse HEAD)"
printf '# v2\n' >>"$r/Formula/gnomad.rb"
git -C "$r" commit -qam 'commit 1: bump gnomad'
printf 'docs\n' >>"$r/README.md"
git -C "$r" commit -qam 'commit 2: update docs'
check "gnomad" "multi-commit push uses PUSH_BEFORE" "$r" EVENT_NAME=push "PUSH_BEFORE=$before"

# 12. Push with all-zeros PUSH_BEFORE falls back to HEAD^1.
r="$tmp/push-zeros"
init_repo "$r"
printf '# v2\n' >>"$r/Formula/tinty.rb"
git -C "$r" commit -qam 'bump tinty'
check "tinty" "all-zeros PUSH_BEFORE falls back to HEAD^1" "$r" EVENT_NAME=push PUSH_BEFORE=0000000000000000000000000000000000000000

# 13. Nested file under Formula/ is ignored.
r="$tmp/nested"
init_repo "$r"
mkdir -p "$r/Formula/sub"
printf 'helper\n' >"$r/Formula/sub/helper.rb"
git -C "$r" add .
git -C "$r" commit -qm 'add nested file'
check "" "nested file under Formula/ is ignored" "$r" EVENT_NAME=pull_request

[ "$fails" -eq 0 ] && echo "changed-formulae: all tests passed"
exit "$fails"
