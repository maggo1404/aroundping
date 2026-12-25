#!/bin/sh
# Runs swift for the package in Docker on Linux: scripts/kit.sh <scratch-name> build|test [args...]
# Each parallel worker uses its own scratch name, so builds do not block each other.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
name=$1; cmd=$2; shift 2
exec docker run --rm --network host -v "$root:/repo" -w /repo/Packages/AroundPingKit swift:6.3-noble \
  swift "$cmd" --scratch-path "/repo/Packages/AroundPingKit/.build-$name" "$@"
