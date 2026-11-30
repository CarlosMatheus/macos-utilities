#!/bin/bash
# Opens the real window for about five seconds and drives it with synthesized
# key presses and clicks. Uses throwaway settings and a silent alarm; the
# clipboard is used briefly and restored. Needs a logged-in desktop session.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
bash "$PROJECT_DIR/build.sh"
"$PROJECT_DIR/build/Floating Timer.app/Contents/MacOS/FloatingTimer" --live-check
