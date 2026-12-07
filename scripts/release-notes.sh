#!/usr/bin/env bash
# Prints the release notes for a version from CHANGELOG.md.
# Usage: release-notes.sh <version> <owner/repo> [CHANGELOG.md]
#
# Fails when the changelog has no section for the version, so a release cannot
# go out undocumented. A pre-release (a version containing '-') without its own
# section uses the Unreleased section instead.
set -euo pipefail
version=${1:?version} repo=${2:?owner/repo} changelog=${3:-CHANGELOG.md}

# Prints the body of "## [<name>]" up to the next "## [" heading, with the
# wrapped continuation lines of list items joined, so GitHub does not render
# them as hard line breaks. The second line of output is the previous version.
section() {
  awk -v name="$1" '
    function flush() { if (have) print line; have = 0 }
    index($0, "## [") == 1 {
      if (found) { prev = substr($0, 5); sub(/\].*/, "", prev); exit }
      if (index($0, "## [" name "]") == 1) { found = 1; next }
    }
    # Link definitions at the end of the file are not part of any section.
    found && /^\[[^]]+\]: / { exit }
    found && /^  [^ ]/ && have { sub(/^ +/, ""); line = line " " $0; next }
    found { flush(); line = $0; have = 1 }
    END {
      if (!found) exit 1
      flush()
      print "\001" prev
    }
  ' "$changelog"
}

if ! out=$(section "$version"); then
  if [[ $version == *-* ]] && out=$(section "Unreleased"); then
    :
  else
    echo "release-notes.sh: no '## [$version]' section in $changelog" >&2
    exit 1
  fi
fi

# The last line is the previous version, after a \001 marker.
prev=${out##*$'\001'}
body=$(printf '%s\n' "${out%$'\001'*}" | sed -e '/./,$!d')
if [[ -z ${body//[[:space:]]/} ]]; then
  echo "release-notes.sh: the $version section in $changelog is empty" >&2
  exit 1
fi

printf '%s\n\n' "$body"
# shellcheck disable=SC2016 # the backticks are Markdown
printf '**Install:** `brew install %s/tap/codebale` (or `brew upgrade codebale`), or download a binary below.\n' "${repo%%/*}"
if [[ -n $prev && $prev != Unreleased ]]; then
  printf '\n**Full changes:** https://github.com/%s/compare/v%s...v%s\n' "$repo" "$prev" "$version"
fi
