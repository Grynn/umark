#!/usr/bin/env bash
# Run from any checkout. Only prepare and --dry-run build the application.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
exec python3 -B scripts/release.py "$@"
