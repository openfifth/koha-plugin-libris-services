#!/usr/bin/env bash
# Compare what the old KohaServices Plack apps and this plugin answer for the same requests.
#
#   misc/compare-with-old.sh OLD_BASE NEW_BASE QUERIES_FILE
#
#   OLD_BASE      where the old mounts answer, e.g. https://opac.example.org
#   NEW_BASE      where the plugin answers, e.g. https://opac.example.org/api/v1/contrib/librisservices
#   QUERIES_FILE  one query string per line, e.g. bibid=1234567 or isbn=9780306406157
#
# Set OLD_CHARSET if the old service does not answer in ISO-8859-1 (default). Prints a diff
# of the pretty-printed XML for every request that differs, and a summary. Exit status 1 if any differ.
# Expected differences are listed in DEVELOPMENT.md ("Comparing with the old services").
set -euo pipefail

if [ $# -ne 3 ]; then
  echo "usage: $0 OLD_BASE NEW_BASE QUERIES_FILE" >&2
  exit 2
fi
old_base=${1%/}
new_base=${2%/}
queries=$3
charset=${OLD_CHARSET:-ISO-8859-1}

# The XML declaration differs on purpose (the plugin answers in UTF-8), so compare the documents
normalise() { sed '1s/^<?xml[^>]*?>//' | xmllint --format - 2>/dev/null || true; }

same=0
different=0
while IFS= read -r query || [ -n "$query" ]; do
  [ -z "$query" ] && continue
  old=$(curl -s -m 30 "$old_base/loan-status?$query" | iconv -f "$charset" -t UTF-8 | normalise)
  new=$(curl -s -m 30 "$new_base/loan-status?$query" | normalise)
  if [ "$old" = "$new" ]; then
    same=$((same + 1))
  else
    different=$((different + 1))
    echo "== DIFFERENT: $query"
    diff <(printf '%s\n' "$old") <(printf '%s\n' "$new") || true
  fi
done <"$queries"

echo "same: $same, different: $different"
[ "$different" -eq 0 ]
