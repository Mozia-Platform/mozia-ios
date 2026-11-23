#!/usr/bin/env bash
# The realtime record type must not expose a record ACL: a subscriber would learn which
# other app users can read a record, and which fields are hidden from whom.
#
# Extracts the body of `struct LiveQueryRecord` (brace-matched) and of every extension of
# it from Sources/Mozia, and fails if any of them mentions `acl`. Fails too if the struct
# cannot be found, so moving or renaming it cannot make the guard pass vacuously (the
# previous guard grepped Types.swift, where the struct does not live).
#
#   scripts/check-livequery-acl.sh [sources-dir]
#   scripts/check-livequery-acl.sh --self-test   # proves the guard catches an injected ACL
set -euo pipefail

extract() { # <pattern> <file...>: print every brace-matched block whose header matches
  awk -v pat="$1" '
    !inside && $0 ~ pat { inside = 1; depth = 0; started = 0 }
    inside {
      print FILENAME ":" FNR ": " $0
      line = $0
      opens = gsub(/\{/, "{", line); closes = gsub(/\}/, "}", line)
      depth += opens - closes
      if (opens > 0) started = 1
      if (started && depth <= 0) inside = 0
    }' "${@:2}"
}

check() {
  local src=$1
  local files
  files=$(find "$src" -name '*.swift' | sort)
  [ -n "$files" ] || { echo "error: no Swift sources under $src"; return 1; }
  # shellcheck disable=SC2086
  local body
  body=$(extract 'struct[ \t]+LiveQueryRecord([^A-Za-z0-9_]|$)' $files)
  if [ -z "$body" ]; then
    echo "error: struct LiveQueryRecord not found under $src; update this guard if it moved"
    return 1
  fi
  # shellcheck disable=SC2086
  body+=$'\n'$(extract 'extension[ \t]+([A-Za-z0-9_]+\.)*LiveQueryRecord([^A-Za-z0-9_]|$)' $files)
  if printf '%s\n' "$body" | grep -Ein '(^|[^A-Za-z0-9_])acl([^A-Za-z0-9_]|$)'; then
    echo "error: the live-query record type references an ACL (lines above)"
    return 1
  fi
  echo "ok: LiveQueryRecord ($(printf '%s\n' "$body" | grep -c . ) lines inspected) has no ACL"
}

if [ "${1:-}" = "--self-test" ]; then
  root=$(cd "$(dirname "$0")/.." && pwd)
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  cp -R "$root/Sources/Mozia" "$tmp/clean"
  check "$tmp/clean" >/dev/null || { echo "self-test: the clean tree must pass"; exit 1; }

  cp -R "$root/Sources/Mozia" "$tmp/field"
  perl -0pi -e 's/(struct LiveQueryRecord[^{]*\{\n)/$1        public let acl: [String: AnyCodable]?\n/' "$tmp/field/LiveQuery.swift"
  if check "$tmp/field" >/dev/null; then echo "self-test FAILED: an injected acl property was not caught"; exit 1; fi

  cp -R "$root/Sources/Mozia" "$tmp/ext"
  printf '\nextension LiveQueryEventPayload.LiveQueryRecord {\n    public var acl: [String: AnyCodable]? { nil }\n}\n' >> "$tmp/ext/Types.swift"
  if check "$tmp/ext" >/dev/null; then echo "self-test FAILED: an ACL added in an extension was not caught"; exit 1; fi

  cp -R "$root/Sources/Mozia" "$tmp/moved"
  perl -0pi -e 's/struct LiveQueryRecord/struct LiveRecordRenamed/' "$tmp/moved/LiveQuery.swift"
  if check "$tmp/moved" >/dev/null; then echo "self-test FAILED: a missing struct passed"; exit 1; fi

  echo "self-test ok: injected property, extension and missing struct are all caught"
  exit 0
fi

check "${1:-$(cd "$(dirname "$0")/.." && pwd)/Sources/Mozia}"
