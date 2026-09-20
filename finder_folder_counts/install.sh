#!/bin/bash
# Builds, installs the menu-bar app, enables login startup, and starts it.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
bash "$PROJECT_DIR/build.sh"
"$PROJECT_DIR/build/Folder Counts.app/Contents/MacOS/FolderCounts" --install
