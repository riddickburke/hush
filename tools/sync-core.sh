#!/bin/bash
# Keeps Core/ byte-identical between scrub and hush.
#
#   tools/sync-core.sh              copy canonical Core -> the other repo
#   tools/sync-core.sh --check      report drift, exit 1 if any (for CI / pre-push)
#   tools/sync-core.sh <other-repo> point at a sibling checkout explicitly
#
# scrub is canonical: logic is developed there, and hush only differs in its UI
# layer plus AppIdentity.swift. Anything that lives in Core must not know which
# app it is in — that is the whole contract this script enforces.
set -euo pipefail

cd "$(dirname "$0")/.."
SELF_ROOT="$PWD"
SELF_NAME="$(basename "$SELF_ROOT")"

CHECK=0
OTHER=""
for arg in "$@"; do
  case "$arg" in
    --check) CHECK=1 ;;
    *) OTHER="$arg" ;;
  esac
done

case "$SELF_NAME" in
  scrub) SELF_CORE="$SELF_ROOT/Sources/Scrub/Core"; DEFAULT_OTHER="$SELF_ROOT/../hush"; OTHER_SUB="Sources/Hush/Core" ;;
  hush)  SELF_CORE="$SELF_ROOT/Sources/Hush/Core";  DEFAULT_OTHER="$SELF_ROOT/../scrub"; OTHER_SUB="Sources/Scrub/Core" ;;
  *) echo "unknown repo: $SELF_NAME (expected scrub or hush)" >&2; exit 2 ;;
esac

[ -n "$OTHER" ] || OTHER="$DEFAULT_OTHER"
if [ ! -d "$OTHER" ]; then
  echo "sibling repo not found at $OTHER" >&2
  echo "clone it next to this one, or pass the path as an argument" >&2
  exit 2
fi
OTHER_ROOT="$(cd "$OTHER" && pwd)"
OTHER_CORE="$OTHER_ROOT/$OTHER_SUB"
[ -d "$OTHER_CORE" ] || { echo "no Core at $OTHER_CORE" >&2; exit 2; }

# Whichever side is scrub holds the canonical copy.
if [ "$SELF_NAME" = "scrub" ]; then
  FROM="$SELF_CORE"; TO="$OTHER_CORE"
else
  FROM="$OTHER_CORE"; TO="$SELF_CORE"
fi

echo "canonical: $FROM"
echo "target:    $TO"

# Core must never reference an app by name; AppIdentity.swift is the seam.
BAD=0
if grep -rlE '\b(Scrub|Hush|scrub|hush)\b' "$FROM"/*.swift 2>/dev/null | grep -q .; then
  echo
  echo "app names found in Core (must go through AppIdentity):"
  grep -rnE '\b(Scrub|Hush|scrub|hush)\b' "$FROM"/*.swift | sed 's/^/  /'
  BAD=1
fi

DRIFT=0
for f in "$FROM"/*.swift; do
  base="$(basename "$f")"
  if [ ! -f "$TO/$base" ]; then
    echo "  + $base (missing in target)"
    DRIFT=1
  elif ! cmp -s "$f" "$TO/$base"; then
    echo "  ~ $base (differs)"
    DRIFT=1
  fi
done
for f in "$TO"/*.swift; do
  base="$(basename "$f")"
  [ -f "$FROM/$base" ] || { echo "  - $base (only in target)"; DRIFT=1; }
done

if [ "$CHECK" = "1" ]; then
  if [ "$DRIFT" = "0" ] && [ "$BAD" = "0" ]; then
    echo "core is in sync"
    exit 0
  fi
  echo
  echo "out of sync — run tools/sync-core.sh to fix"
  exit 1
fi

[ "$BAD" = "0" ] || { echo; echo "refusing to sync while Core names an app" >&2; exit 1; }

if [ "$DRIFT" = "0" ]; then
  echo "already in sync, nothing to do"
  exit 0
fi

rm -f "$TO"/*.swift
cp "$FROM"/*.swift "$TO"/
echo "synced $(ls -1 "$TO"/*.swift | wc -l | tr -d ' ') files"
