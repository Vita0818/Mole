#!/bin/bash
# Reuse read-only Homebrew discovery within one GUI command. The upstream
# detector still verifies each app's exact path; removal verification stays live.
set -euo pipefail

GUI_BREW_LIST_OUTPUT=$(create_temp_file)
GUI_BREW_LIST_STATUS=$(create_temp_file)

gui_brew_detection_probe() {
    local duration="$1"
    shift
    # Only get_brew_cask_name enters this callback. In particular,
    # is_brew_cask_installed after a removal must query Homebrew again.
    local MOLE_GUI_BREW_DETECTION=0
    # `brew info` otherwise fetches public installation statistics. They are
    # irrelevant to ownership, and a cold API cache can consume the deadline.
    local HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_AUTO_UPDATE=1
    export HOMEBREW_NO_ANALYTICS HOMEBREW_NO_AUTO_UPDATE
    if [[ $# -ne 2 || "$1" != list || "$2" != --cask ]]; then
        _mole_brew_probe "$duration" "$@"
        return $?
    fi

    # Upstream discovery calls are sequential, but run in command
    # substitutions. Files keep the result available across those subshells.
    local status=0
    if [[ ! -s "$GUI_BREW_LIST_STATUS" ]]; then
        _mole_brew_probe "$duration" "$@" > "$GUI_BREW_LIST_OUTPUT" || status=$?
        printf '%s\n' "$status" > "$GUI_BREW_LIST_STATUS"
    fi
    IFS= read -r status < "$GUI_BREW_LIST_STATUS" || return 2
    cat "$GUI_BREW_LIST_OUTPUT" || return 2
    return "$status"
}

# Only one live find result is prefetched at a time. Every subsequent root,
# and every final pre-teardown scan, replaces this temporary index completely.
GUI_LIVE_INFO_CACHE=""
GUI_LIVE_INFO_STATUS=""
GUI_LIVE_INFO_BUNDLE=""
GUI_LIVE_INFO_LOWER=""

gui_prepare_live_metadata() {
    GUI_LIVE_INFO_CACHE=""
    [[ -x "$GUI_ENGINE_ROOT/bin/apps-native" ]] || return 0
    local output duration
    output=$(create_temp_dir) || return 0
    duration=$(_mole_timeout_with_deadline "$MOLE_TIMEOUT_QUICK_DETECT_SEC" "$2") || return 0
    # Failure is a performance miss, never an absence proof. The caller's
    # original per-file probe and partial-scan behavior remain the fallback.
    run_with_timeout "$duration" "$GUI_ENGINE_ROOT/bin/apps-native" --metadata-cache "$output" < "$1" || return 0
    GUI_LIVE_INFO_CACHE="$output"
}

gui_read_live_info() {
    local info="$1" current rest inode file expected
    GUI_LIVE_INFO_STATUS=""; GUI_LIVE_INFO_BUNDLE=""; GUI_LIVE_INFO_LOWER=""
    [[ -n "$GUI_LIVE_INFO_CACHE" && -f "$info" && ! -L "$info" ]] || return 125
    current=$(/usr/bin/stat -f '%d:%i:%Fm:%Fc:%z' "$info" 2>/dev/null) || return 125
    rest="${current#*:}"; inode="${rest%%:*}"
    file="$GUI_LIVE_INFO_CACHE/${current%%:*}_$inode"
    [[ -f "$file" && ! -L "$file" ]] || return 125
    {
        IFS= read -r -d '' expected || return 125
        IFS= read -r -d '' GUI_LIVE_INFO_STATUS || return 125
        IFS= read -r -d '' GUI_LIVE_INFO_BUNDLE || return 125
        IFS= read -r -d '' GUI_LIVE_INFO_LOWER || return 125
    } < "$file"
    [[ "$current" == "$expected" && ( "$GUI_LIVE_INFO_STATUS" == 0 || "$GUI_LIVE_INFO_STATUS" == 1 ) ]] || return 125
    [[ "$GUI_LIVE_INFO_STATUS" == 1 || ( -n "$GUI_LIVE_INFO_BUNDLE" && -n "$GUI_LIVE_INFO_LOWER" ) ]] || return 125
    return 0
}

gui_live_bundle_id() {
    gui_read_live_info "$1" || return 125
    printf '%s' "$GUI_LIVE_INFO_BUNDLE"
    return "$GUI_LIVE_INFO_STATUS"
}

gui_live_bundle_excludes() {
    gui_read_live_info "$1" || return 1
    [[ "$GUI_LIVE_INFO_STATUS" == 1 || "$GUI_LIVE_INFO_LOWER" != "$2" ]]
}
