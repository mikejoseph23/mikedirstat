#!/bin/bash
# Build, sign and launch MikeDirStat.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/make-app.sh
open build/MikeDirStat.app
