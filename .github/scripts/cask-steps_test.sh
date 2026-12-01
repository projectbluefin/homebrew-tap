#!/usr/bin/env bash
# Runs the shell scripts embedded in the casks' install and uninstall steps
# against throwaway fixtures: `.github/scripts/cask-steps_test.sh`.
# `brew test-bot --only-tap-syntax` parses the casks but never executes these.
set -euo pipefail
cd "$(dirname "$0")/../.."

fails=0
fail() { echo "FAIL: $1"; fails=$((fails + 1)); }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# shellcheck source=SCRIPTDIR/cask-snippet.sh
source .github/scripts/cask-snippet.sh

# --- bluefin-wallpapers-extra: preflight rewrites ~ in XML to the user home ---
pre=$(snippet Casks/bluefin-wallpapers-extra.rb preflight_steps)
home="$tmp/h&o|m\\e"
staged="$tmp/pre-staged"
mkdir -p "$home" "$staged/gnome-background-properties/nested"
ln -s "$home" "$staged/.user-home"
printf '<filename>~/.local/share/backgrounds/bluefin/dusk/dusk-day.jxl</filename>\n' \
  >"$staged/gnome-background-properties/dusk.xml"
printf '<filename>~/a</filename><filename>~/b</filename>\n' \
  >"$staged/gnome-background-properties/nested/two.xml"
printf 'keep ~ here\n' >"$staged/README.txt"
(cd "$staged" && /bin/sh -eu -c "$pre") || fail "wallpapers preflight exited non-zero"

[ "$(cat "$staged/gnome-background-properties/dusk.xml")" = \
  "<filename>$home/.local/share/backgrounds/bluefin/dusk/dusk-day.jxl</filename>" ] ||
  fail "preflight did not substitute a home path containing &, | and \\"
[ "$(cat "$staged/gnome-background-properties/nested/two.xml")" = \
  "<filename>$home/a</filename><filename>$home/b</filename>" ] ||
  fail "preflight missed nested XML or a second ~ on the same line"
[ "$(cat "$staged/README.txt")" = "keep ~ here" ] || fail "preflight rewrote a non-XML file"
[ -z "$(find "$staged" -name '*.brew-home-backup')" ] || fail "preflight left sed backup files behind"

# --- bluefin-wallpapers-extra: postflight links images into per-wallpaper folders ---
post=$(snippet Casks/bluefin-wallpapers-extra.rb postflight_steps)
staged="$tmp/post-staged"
user="$tmp/post-home"
bg="$user/.local/share/backgrounds/bluefin"
props="$user/.local/share/gnome-background-properties"
mkdir -p "$staged/images" "$staged/gnome-background-properties" "$bg" "$props"
touch "$staged/images/"{dusk-day.jxl,dusk-night.jxl,lazy-days.jxl,v1.2.png}
touch "$staged/gnome-background-properties/dusk.xml"
run_post() { (cd "$staged" && WALLPAPER_HOME="$user" /bin/bash -eu -c "$post"); }
run_post || fail "wallpapers postflight exited non-zero"
run_post || fail "wallpapers postflight is not re-runnable over existing links"

for link in dusk/dusk-day.jxl dusk/dusk-night.jxl lazy-days/lazy-days.jxl v1.2/v1.2.png; do
  [ "$(readlink "$bg/$link")" = "$staged/images/${link#*/}" ] || fail "postflight did not link $link"
done
[ ! -e "$bg/lazy" ] || fail "postflight stripped -day from inside lazy-days"
[ "$(readlink "$props/dusk.xml")" = "$staged/gnome-background-properties/dusk.xml" ] ||
  fail "postflight did not link gnome-background-properties/dusk.xml"
[ "$(find "$bg" -mindepth 1 -maxdepth 1 | wc -l)" -eq 3 ] || fail "postflight created unexpected folders"

empty="$tmp/post-empty"
mkdir -p "$empty"
(cd "$empty" && WALLPAPER_HOME="$tmp/empty-home" /bin/bash -eu -c "$post") ||
  fail "postflight fails when the archive has no images or properties"

# --- chairlift: uninstall recompiles the schemas other applications left ---
uninst=$(snippet Casks/chairlift.rb uninstall_postflight_steps)
compiler=/usr/bin/glib-compile-schemas
[ "$(grep -c "$compiler" <<<"$uninst")" -eq 1 ] || fail "chairlift uninstall no longer calls $compiler once"
stub="$tmp/glib-compile-schemas"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\n' "$tmp/compiled" >"$stub"
chmod +x "$stub"
uninst=${uninst//"$compiler"/"$stub"}
schemas=.user-home/.local/share/glib-2.0/schemas

run_uninst() { # case-dir
  mkdir -p "$1/home"
  ln -sfn "$1/home" "$1/.user-home"
  : >"$tmp/compiled"
  (cd "$1" && /bin/sh -eu -c "$uninst")
}

case_dir="$tmp/no-dir"
run_uninst "$case_dir" || fail "chairlift uninstall fails when the schema directory is absent"
[ ! -s "$tmp/compiled" ] || fail "chairlift uninstall compiled a missing schema directory"

case_dir="$tmp/others"
mkdir -p "$case_dir/$schemas"
touch "$case_dir/$schemas/org.example.other.gschema.xml" "$case_dir/$schemas/gschemas.compiled"
run_uninst "$case_dir" || fail "chairlift uninstall fails when other schemas remain"
[ "$(cat "$tmp/compiled")" = "$schemas" ] || fail "chairlift uninstall did not recompile the remaining schemas"
[ -e "$case_dir/$schemas/gschemas.compiled" ] || fail "chairlift uninstall deleted a cache other schemas need"

case_dir="$tmp/only-cache"
mkdir -p "$case_dir/$schemas"
touch "$case_dir/$schemas/gschemas.compiled"
run_uninst "$case_dir" || fail "chairlift uninstall fails when only the compiled cache remains"
[ ! -s "$tmp/compiled" ] || fail "chairlift uninstall compiled an empty schema directory"
[ ! -e "$case_dir/$schemas/gschemas.compiled" ] || fail "chairlift uninstall left a stale compiled cache"

# --- every cask: uninstall removes exactly the files install copied home ---
# Install and uninstall name these files in two separate lists. A file missing
# from the second stays behind after `brew uninstall`; a settings schema that
# stays behind also keeps the compiled cache from ever being dropped. A path
# only the second names would delete a file the cask never installed.
copied_and_removed() { # cask: print "copy PATH" and "remove PATH" lines
  awk '
    { sub(/^[[:space:]]+/, "") }
    /^#/ { next }
    { buf = (buf == "" ? $0 : buf " " $0) }
    !/,$/ { print buf; buf = "" }
  ' "$1" | while IFS= read -r stmt; do
    if [[ $stmt == copy\ * ]]; then
      if ! [[ $stmt =~ ^copy\ \"[^\"]+\",\ *\"([^\"]+)\",\ *target_base:\ :home$ ]]; then
        echo "cannot parse: $stmt" >&2
        return 1
      fi
      echo "copy ${BASH_REMATCH[1]}"
    elif [[ $stmt == remove\ * && $stmt != *symlink_target_contains:* ]]; then
      if ! [[ $stmt =~ ^remove\ \[(.+)\],\ *base:\ :home$ ]]; then
        echo "cannot parse: $stmt" >&2
        return 1
      fi
      grep -oE '"[^"]+"' <<<"${BASH_REMATCH[1]}" | sed -E 's/^"(.*)"$/remove \1/'
    fi
  done
}

with_copies=0
for cask in Casks/*.rb; do
  name=$(basename "$cask" .rb)
  if ! pairs=$(copied_and_removed "$cask"); then
    fail "$name copy or remove steps could not be read"
    continue
  fi
  copied=$(sed -n 's/^copy //p' <<<"$pairs" | sort)
  removed=$(sed -n 's/^remove //p' <<<"$pairs" | sort)
  [ -z "$copied" ] || with_copies=$((with_copies + 1))
  while IFS= read -r path; do
    [ -z "$path" ] || fail "$name uninstall leaves $path behind"
  done < <(comm -23 <(echo "$copied") <(echo "$removed"))
  while IFS= read -r path; do
    [ -z "$path" ] || fail "$name uninstall removes $path, which no copy step installs"
  done < <(comm -13 <(echo "$copied") <(echo "$removed"))
done
[ "$with_copies" -gt 0 ] || fail "no cask copies files into the home directory; the uninstall check saw nothing"

# --- bluefin-report, chairlift: preflight rewrites make menu launches work ---
# A menu launch has no Homebrew PATH. The preflight `inreplace` steps point the
# wrapper at this prefix's brew and binary, and the .desktop entry at the
# wrapper. Apply them, as Homebrew would, to copies of the release files and
# run the result with nothing from Homebrew on PATH.

# inreplaces CASK: print FILE, BEFORE and AFTER (NUL-separated) for each
# `inreplace` call, with Ruby's \" and \\ escapes undone.
inreplaces() {
  awk '
    { sub(/^[[:space:]]+/, "") }
    /^#/ { next }
    { buf = (buf == "" ? $0 : buf " " $0) }
    !/,$/ { if (buf ~ /^inreplace /) print buf; buf = "" }
  ' "$1" | while IFS= read -r stmt; do
    s='"((\\.|[^"\\])*)"' esc='\\[^"\\]'
    if ! [[ $stmt =~ ^inreplace\ $s,\ *$s,\ *$s$ ]]; then
      echo "cannot parse: $stmt" >&2
      return 1
    fi
    for arg in "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[5]}"; do
      if [[ $arg == *'#{'* || $arg =~ $esc ]]; then
        echo "needs Ruby evaluation: $stmt" >&2
        return 1
      fi
      arg=${arg//'\"'/'"'}
      printf '%s\0' "${arg//'\\'/'\'}"
    done
  done
}

check_launcher() { # cask app wrapper desktop wrapper-body desktop-exec
  local cask=Casks/$1.rb app=$2 wrapper=$3 desktop=$4 dir="$tmp/launch-$1"
  local prefix="$dir/brew prefix" file before after content target out applied=0
  mkdir -p "$dir/staged/data" "$prefix/bin" "$dir/decoy"
  printf '%s\n' "$5" >"$dir/staged/$wrapper"
  printf '[Desktop Entry]\nName=%s\nExec=%s\n' "$app" "$6" >"$dir/staged/$desktop"

  inreplaces "$cask" >"$dir/inreplaces" || { fail "$1 inreplace steps could not be read"; return; }
  while IFS= read -r -d '' file && IFS= read -r -d '' before && IFS= read -r -d '' after; do
    [ -f "$dir/staged/$file" ] || { fail "$1 inreplace names unexpected file $file"; continue; }
    content=$(<"$dir/staged/$file")
    [[ $content == *"$before"* ]] || fail "$1 inreplace finds no \"$before\" in $file"
    after=${after//'{{HOMEBREW_PREFIX}}'/$prefix}
    printf '%s\n' "${content//"$before"/"$after"}" >"$dir/staged/$file"
    applied=$((applied + 1))
  done <"$dir/inreplaces"
  [ "$applied" -gt 0 ] || { fail "$1 has no inreplace steps to check"; return; }

  target=$(sed -nE "s|^[[:space:]]*binary \"$wrapper\", target: \"([^\"]+)\".*|\\1|p" "$cask")
  [ -n "$target" ] || { fail "$1 does not link $wrapper as a binary"; return; }
  ln -s "$dir/staged/$wrapper" "$prefix/bin/$target"
  [ "$(grep '^Exec=' "$dir/staged/$desktop")" = "Exec=\"$prefix/bin/$target\"" ] ||
    fail "$1 desktop entry does not launch the linked $target"
  ! grep -q /home/linuxbrew "$dir/staged/$wrapper" || fail "$1 wrapper still names the default brew prefix"

  # The stub brew records how shellenv was called and leaves PATH alone, so
  # only an absolute exec reaches the prefix's binary instead of the decoy.
  cat >"$prefix/bin/brew" <<'EOF'
#!/bin/sh
echo "export SHELLENV_ARGS='$*'"
EOF
  cat >"$prefix/bin/$app" <<'EOF'
#!/bin/sh
printf 'app:%s:' "$SHELLENV_ARGS"; printf '[%s]' "$@"
EOF
  printf '#!/bin/sh\necho decoy\n' >"$dir/decoy/$app"
  chmod +x "$prefix/bin/brew" "$prefix/bin/$app" "$dir/decoy/$app" "$dir/staged/$wrapper"

  bash -n "$dir/staged/$wrapper" || fail "$1 wrapper is not valid bash after preflight"
  out=$(env -i HOME="$dir" PATH="$dir/decoy:/usr/bin:/bin" "$prefix/bin/$target" "a b" c) ||
    fail "$1 wrapper exited non-zero"
  [ "$out" = "app:shellenv bash:[a b][c]" ] ||
    fail "$1 wrapper did not load brew shellenv and run the prefix's $app with its arguments (got: $out)"
}

# Wrapper and desktop text as shipped in the releases these casks install.
release_wrapper='#!/bin/bash
BREW_PATH="/home/linuxbrew/.linuxbrew/bin/brew"
if [ -f "$BREW_PATH" ]; then
    eval "$($BREW_PATH shellenv)"
fi
exec APP "$@"'
check_launcher bluefin-report bluefin-report data/bluefin-report-wrapper.sh \
  data/io.projectbluefin.Report.desktop "${release_wrapper/APP/bluefin-report}" bluefin-report
check_launcher chairlift chairlift data/chairlift-wrapper.sh \
  data/io.projectbluefin.chairlift.desktop "${release_wrapper/APP/chairlift}" chairlift-wrapper

[ "$fails" -eq 0 ] && echo "cask-steps: all checks passed"
exit "$fails"
