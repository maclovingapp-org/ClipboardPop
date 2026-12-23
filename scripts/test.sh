#!/bin/bash
# Runs every automated check: Core unit/integration tests and a warnings-as-errors Release build.
set -euo pipefail
cd "$(dirname "$0")/.."
echo "▸ Core tests"; (cd Packages/ClipboardPopCore && swift test 2>&1 | tail -3)
echo "▸ Release build (zero warnings)"; scripts/build.sh --release
