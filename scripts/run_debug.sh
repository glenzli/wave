#!/bin/sh
set -eu
script_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repository_root=$(CDPATH= cd -- "$script_directory/.." && pwd)
repository_parent=$(dirname -- "$repository_root")
local_build_root=${WAVE_LOCAL_BUILD_ROOT:-"$repository_parent/.wave-local-build"}
app="$local_build_root/current-debug/Wave.app"
binary="$app/Contents/MacOS/Wave"
log_root=${WAVE_DEBUG_LOG_ROOT:-"$local_build_root/logs"}
case "${1:-}" in
    -h|--help) echo 'Usage: run_debug.sh [--foreground] [--edit AUDIO ... | --project PROJECT | --vox-clip RESULT | --resume-editor DIRECTORY]'; exit 0;;
esac
[ -x "$binary" ] || { echo "Wave has no promoted Debug build: $binary" >&2; exit 69; }
if [ "${1:-}" = "--check" ]; then
    echo "canonical Wave Debug app: $app"
    exit 0
fi
if [ "${1:-}" = "--foreground" ]; then shift; exec "$binary" "$@"; fi
mkdir -p "$log_root"
nohup "$binary" "$@" >>"$log_root/wave-debug.log" 2>&1 </dev/null &
echo "Wave started (pid $!). Log: $log_root/wave-debug.log"
