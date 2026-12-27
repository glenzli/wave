#!/bin/sh

# Report or safely prune Wave-managed local build artifacts. It deliberately
# never touches unmarked /private/tmp candidates, catalogs, caches, or models.
set -eu

usage() {
    cat <<'EOF'
usage:
  ./scripts/prune_local_builds.sh [--apply] [--scratch] [--releases]
                                  [--keep-releases COUNT]
                                  [--older-than-hours HOURS]
                                  [--all-scratch] [--report-legacy-tmp]
  ./scripts/prune_local_builds.sh --pin-release RELEASE_ID
  ./scripts/prune_local_builds.sh --unpin-release RELEASE_ID

Without --apply this command only reports candidates. It only removes managed
scratch directories carrying this checkout's marker and verified Debug releases.

--scratch                 Consider only managed scratch builds.
--releases                Consider only old Debug releases.
--keep-releases COUNT     Preserve the newest COUNT releases (default: 3).
--pin-release RELEASE_ID  Preserve a verified Debug release for reproduction.
--unpin-release RELEASE_ID  Return a release to normal retention.
--older-than-hours HOURS  Scratch age threshold (default: 24).
--all-scratch             Ignore the scratch age threshold, but still skip a
                          candidate whose recorded creator process is alive.
--report-legacy-tmp       Report unowned /private/tmp/echo-* directories;
                          they are never deleted by this command.
--apply                   Perform the reported safe removals.
EOF
}

apply=0
include_scratch=1
include_releases=1
report_legacy_tmp=0
keep_releases=3
older_than_hours=24
all_scratch=0
release_pin_action=
release_pin_id=

while [ "$#" -gt 0 ]; do
    case "$1" in
        --apply) apply=1 ;;
        --scratch) include_scratch=1; include_releases=0 ;;
        --releases) include_releases=1; include_scratch=0 ;;
        --keep-releases)
            shift
            keep_releases=${1:-}
            ;;
        --older-than-hours)
            shift
            older_than_hours=${1:-}
            ;;
        --all-scratch) all_scratch=1 ;;
        --report-legacy-tmp) report_legacy_tmp=1 ;;
        --pin-release|--unpin-release)
            if [ "$#" != 2 ] || [ "$apply" = 1 ]; then
                usage >&2
                exit 64
            fi
            release_pin_action=$1
            release_pin_id=$2
            shift
            ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 64 ;;
    esac
    shift
done

case "$keep_releases" in
    ''|*[!0-9]*) echo "prune local builds: --keep-releases requires a non-negative integer" >&2; exit 64 ;;
esac
case "$older_than_hours" in
    ''|*[!0-9]*) echo "prune local builds: --older-than-hours requires a non-negative integer" >&2; exit 64 ;;
esac

script_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repository_root=$(CDPATH= cd -- "$script_directory/.." && pwd)
repository_parent=$(dirname -- "$repository_root")
local_build_root=${WAVE_LOCAL_BUILD_ROOT:-"$repository_parent/.wave-local-build"}
if [ -d "$local_build_root" ]; then
    local_build_root=$(CDPATH= cd -- "$local_build_root" && pwd -P)
fi
scratch_root="$local_build_root/scratch"
release_root="$local_build_root/releases/debug"
current_link="$local_build_root/current-debug"
now_epoch=$(date +%s)
scratch_cutoff_epoch=$((now_epoch - older_than_hours * 3600))

verified_release() {
    [ -d "$1" ] && [ ! -L "$1" ] && [ ! -L "$1/build-manifest.txt" ] &&
        grep -qx 'schema=wave-canonical-debug-build-v1' "$1/build-manifest.txt" 2>/dev/null
}

if [ -n "$release_pin_action" ]; then
    case "$release_pin_id" in
        ''|.*|*[!a-zA-Z0-9._-]*)
            echo "prune local builds: expected a Debug release ID" >&2
            exit 64
            ;;
    esac
    release="$release_root/$release_pin_id"
    if ! verified_release "$release"; then
        echo "prune local builds: unverified Debug release: $release" >&2
        exit 66
    fi
    pin="$release/.wave-debug-pin"
    if [ "$release_pin_action" = "--pin-release" ]; then
        mkdir -p "$pin"
        echo "pinned: $release"
    elif [ -d "$pin" ] && [ ! -L "$pin" ]; then
        rmdir "$pin"
        echo "unpinned: $release"
    fi
    exit 0
fi

action_word=would-remove
if [ "$apply" = "1" ]; then
    action_word=remove
fi

remove_directory() {
    candidate=$1
    reason=$2
    case "$candidate" in
        "$scratch_root"/desktop.*|"$release_root"/*) ;;
        *)
            echo "prune local builds: refusing an out-of-root removal target: $candidate" >&2
            exit 70
            ;;
    esac
    echo "$action_word: $candidate ($reason)"
    if [ "$apply" = "1" ]; then
        rm -rf "$candidate"
    fi
}

scratch_is_live() {
    candidate=$1
    marker="$candidate/.wave-scratch-build"
    creator_pid=$(sed -n 's/^pid=//p' "$marker" | head -n 1)
    case "$creator_pid" in
        ''|0|*[!0-9]*) return 0 ;;
    esac
    kill -0 "$creator_pid" 2>/dev/null
}

if [ "$include_scratch" = "1" ] && [ -d "$scratch_root" ]; then
    for candidate in "$scratch_root"/desktop.*; do
        [ -d "$candidate" ] && [ ! -L "$candidate" ] || continue
        marker="$candidate/.wave-scratch-build"
        if [ -L "$marker" ] ||
            ! grep -qx 'schema=wave-desktop-scratch-build-v1' "$marker" 2>/dev/null ||
            ! grep -Fqx "source_root=$repository_root" "$marker" 2>/dev/null; then
            echo "skip: $candidate (no matching Wave scratch-build marker)"
            continue
        fi
        if scratch_is_live "$candidate"; then
            echo "skip: $candidate (creator process is alive or could not be identified)"
            continue
        fi
        modified_epoch=$(stat -f %m "$candidate")
        if [ "$all_scratch" != "1" ] && [ "$modified_epoch" -gt "$scratch_cutoff_epoch" ]; then
            echo "skip: $candidate (newer than ${older_than_hours}h)"
            continue
        fi
        remove_directory "$candidate" "inactive managed scratch build"
    done
fi

if [ "$include_releases" = "1" ] && [ -d "$release_root" ]; then
    wave_process_status=0
    pgrep -x Wave >/dev/null 2>&1 || wave_process_status=$?
    case "$wave_process_status" in
    0) echo "skip: Debug release pruning (Wave is running)" ;;
    1)
        current_release=
        if [ -L "$current_link" ]; then
            current_release=$(CDPATH= cd -- "$current_link" 2>/dev/null && pwd -P) || current_release=
        fi
        release_index=0
        ls -1dt "$release_root"/*/ 2>/dev/null | while IFS= read -r candidate; do
            candidate=${candidate%/}
            if ! verified_release "$candidate"; then
                echo "skip: $candidate (unverified release directory)"
                continue
            fi
            release_index=$((release_index + 1))
            if [ "$candidate" = "$current_release" ] || [ "$release_index" -le "$keep_releases" ]; then
                echo "keep: $candidate"
                continue
            fi
            if [ -d "$candidate/.wave-debug-pin" ] && [ ! -L "$candidate/.wave-debug-pin" ]; then
                echo "keep: $candidate (pinned)"
                continue
            fi
            remove_directory "$candidate" "Debug release beyond retention of $keep_releases"
        done
        ;;
    *) echo "skip: Debug release pruning (process check was unavailable)" ;;
    esac
fi

if [ "$report_legacy_tmp" = "1" ]; then
    echo "legacy temporary candidates are report-only and require explicit manual review:"
    for candidate in /private/tmp/echo-*; do
        [ -d "$candidate" ] || continue
        case "$candidate" in
            /private/tmp/echo-*) du -sh "$candidate" ;;
        esac
    done
fi
