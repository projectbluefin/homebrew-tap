#!/usr/bin/env bash
# Exits 0 only when a pull request changes package versions and checksums.
# stdin: `gh api --paginate repos/{owner}/{repo}/pulls/{n}/files` output (one or more JSON arrays).
# Formula release URLs may change only between versioned GitHub tag archives for the same repo.
# Every file must raise its version: a checksum-only change (a re-uploaded release asset) or a
# downgrade goes to a person.
set -euo pipefail

jq -se '
  def version_or_sha_line:
    test("^[-+] *(version \"[0-9A-Za-z._,-]+\"|(sha256 +)?([a-z0-9_]+: *)?\"[0-9a-f]{64}\",?) *$");
  def formula_tag_url_line:
    test("^[-+] +url \"https://github\\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/archive/refs/tags/v[0-9]+(\\.[0-9]+)+\\.tar\\.gz\" *$");
  def normalized_formula_tag_url:
    sub("^[-+] +url \""; "")
    | sub("\" *$"; "")
    | sub("/refs/tags/v[0-9]+(\\.[0-9]+)+\\.tar\\.gz$"; "/refs/tags/v<VERSION>.tar.gz");
  def version_key: [scan("[0-9]+") | tonumber];
  def changed_versions($changes; $sign):
    [$changes[] | select(startswith($sign))
      | (capture("^[-+] *version \"(?<v>[^\"]+)\"") // capture("/archive/refs/tags/v(?<v>[0-9.]+)\\.tar\\.gz\"")) | .v];
  def version_raised($changes):
    changed_versions($changes; "-") as $old
    | changed_versions($changes; "+") as $new
    | ($old | length) == 1 and ($new | length) == 1
      and all($old[0], $new[0]; test("^[0-9]+([.-][0-9]+)*$"))
      and ($new[0] | version_key) > ($old[0] | version_key);
  def safe_formula_url_change($changes):
    [$changes[] | select(test("^- +url "))] as $old
    | [$changes[] | select(test("^\\+ +url "))] as $new
    | if ($old | length) == 0 and ($new | length) == 0 then true
      elif ($old | length) == 1 and ($new | length) == 1
        and ($old[0] | formula_tag_url_line)
        and ($new[0] | formula_tag_url_line)
        and $old[0] != $new[0]
        and ($old[0] | normalized_formula_tag_url) == ($new[0] | normalized_formula_tag_url)
        and any($changes[]; test("^\\+ *(sha256 +)?([a-z0-9_]+: *)?\"[0-9a-f]{64}\",? *$")) then true
      else false end;
  add // [] | length > 0 and all(.[];
    (.filename | test("^(Casks|Formula)/[a-z0-9-]+\\.rb$"))
    and .status == "modified"
    and (. as $file
      | [(.patch // "") | split("\n")[] | select(test("^[-+]"))] as $changes
      | ($changes | length) > 0
        and any($changes[]; test("^\\+"))
        and all($changes[];
          version_or_sha_line
          or (($file.filename | startswith("Formula/")) and formula_tag_url_line))
        and version_raised($changes)
        and (if ($file.filename | startswith("Formula/"))
             then safe_formula_url_change($changes)
             else true end))
  )
' >/dev/null
