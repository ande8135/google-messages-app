#!/usr/bin/env bash
# Tests Relay and builds the file to attach to a GitHub release.
#
#   ./scripts/release.sh 1.0.0   # -> dist/Relay-1.0.0.dmg (a leading "v" is fine)
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="${1:-}"
VERSION="${VERSION#v}"
if [[ $# -ne 1 || ! $VERSION =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "Usage: ./scripts/release.sh <version>, for example 1.0.0" >&2
  exit 1
fi

echo "▸ Testing"
swift test

RELAY_VERSION="$VERSION" ./scripts/build-app.sh --universal --dmg

echo
echo "Attach dist/Relay-${VERSION}.dmg to the v${VERSION} release on GitHub."
