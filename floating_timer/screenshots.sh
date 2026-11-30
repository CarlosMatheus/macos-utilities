#!/bin/bash
# Rebuilds the app and regenerates the README images in docs/ with the
# offscreen renderer. Shows no window and changes no settings.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
DOCS_DIR="$PROJECT_DIR/docs"
BINARY="$PROJECT_DIR/build/Floating Timer.app/Contents/MacOS/FloatingTimer"

bash "$PROJECT_DIR/build.sh"
mkdir -p "$DOCS_DIR"

shot() {
    local name="$1"
    shift
    "$BINARY" --snapshot "$DOCS_DIR/$name.png" --chrome --scale 2 "$@"
}

# The two modes.
shot stopwatch --size 300x130 --mode stopwatch --elapsed 83.4
shot timer --size 300x130 --mode timer --duration 300 --elapsed 23 --dark

# Controls revealed by the pointer, in both appearances.
shot controls-light --size 340x170 --mode stopwatch --elapsed 83.4 --controls
shot controls-dark --size 340x170 --mode timer --duration 1500 --controls --dark

# The same window size at growing lengths of time.
shot time-seconds --size 300x130 --mode stopwatch --elapsed 7.3
shot time-minutes --size 300x130 --mode stopwatch --elapsed 754.5
shot time-hours --size 300x130 --mode stopwatch --elapsed 3725.3
shot time-ten-hours --size 300x130 --mode stopwatch --elapsed 45296.7
shot timer-hours --size 300x130 --mode timer --duration 5400 --dark

# States: paused, typing a length, alarm.
shot state-paused --size 300x130 --mode stopwatch --elapsed 754.5 --paused --dark
shot state-typing --size 300x130 --mode timer --entry 130 --dark
shot state-alarm --size 300x130 --mode timer --duration 5 --elapsed 9 --dark

# A small and a wide window, to show the digits scaling.
shot size-small --size 150x64 --mode stopwatch --elapsed 83.4
shot size-wide --size 460x130 --mode stopwatch --elapsed 3725.3
