#!/bin/bash
# Transport and selection adapters only. Safety policy remains in Mole.
set -euo pipefail

gui_require_confirmation() {
    [[ "${1:-}" == --confirmed ]] || { printf 'Confirmation required.\n' >&2; exit 64; }
}

gui_work_dir() {
    [[ -d "${1:-}" && ! -L "$1" && -O "$1" ]] || exit 64
}

gui_fingerprint() {
    local path="$1" parent meta parent_meta
    [[ -e "$path" && ! -L "$path" ]] || return 1
    parent=$(cd -P "$(dirname "$path")" && pwd) || return 1
    meta=$(/usr/bin/stat -f '%d:%i:%Fm:%Fc:%z:%p' "$path") || return 1
    if [[ "$path" == *.app ]]; then
        [[ ! -L "$path/Contents/Info.plist" ]] || return 1
        if [[ -f "$path/Contents/Info.plist" ]]; then
            meta+="|$(/usr/bin/stat -f '%d:%i:%Fm:%Fc:%z' "$path/Contents/Info.plist")"
        else
            meta+='|no-plist'
        fi
    fi
    parent_meta=$(/usr/bin/stat -f '%d:%i' "$parent") || return 1
    printf '%s|%s|%s' "$meta" "$parent_meta" "$parent"
}

GUI_SELECTED_PATHS=()
GUI_SELECTED_IDENTITIES=()
gui_read_selection() {
    local file="$1" path identity existing
    [[ -f "$file" && ! -L "$file" && -O "$file" ]] || exit 64
    [[ "$(/usr/bin/stat -f '%Lp' "$file")" == 600 ]] || exit 64
    [[ "$(/usr/bin/stat -f '%z' "$file")" -le 1048576 ]] || exit 64
    while IFS= read -r -d '' path; do
        IFS= read -r -d '' identity || exit 64
        [[ "$path" == /* && -n "$identity" ]] || exit 64
        for existing in "${GUI_SELECTED_PATHS[@]+"${GUI_SELECTED_PATHS[@]}"}"; do
            [[ "$existing" != "$path" ]] || exit 64
        done
        GUI_SELECTED_PATHS+=("$path")
        GUI_SELECTED_IDENTITIES+=("$identity")
    done < "$file"
    [[ -z "$path" ]] || exit 64
    [[ ${#GUI_SELECTED_PATHS[@]} -gt 0 ]] || exit 64
}

gui_selected_index() {
    local path="$1" i
    for ((i=0; i<${#GUI_SELECTED_PATHS[@]}; i++)); do
        if [[ "${GUI_SELECTED_PATHS[i]}" == "$path" ]]; then
            [[ "$(gui_fingerprint "$path")" == "${GUI_SELECTED_IDENTITIES[i]}" ]] || return 2
            printf '%s' "$i"
            return 0
        fi
    done
    return 1
}

# Credentials arrive through a pipe, never arguments, environment, files or logs.
# Reuse the upstream authentication/keepalive implementation in this shell.
gui_authorize() {
    [[ "${LIUBAI_ADMIN:-0}" == 1 ]] || return 0
    [[ "${MOLE_TEST_NO_AUTH:-0}" != 1 && "${MOLE_TEST_MODE:-0}" != 1 ]] || {
        printf 'Authentication disabled in test mode.\n' >&2; return 77;
    }
    if [[ "${LIUBAI_PERSISTENT_ADMIN:-0}" == 1 ]]; then
        [[ "${GUI_ACTION:-}" == maintenance-preview || "${GUI_ACTION:-}" == maintenance-run ]] || return 77
        export GUI_MAINTENANCE_CLIENT="$GUI_ENGINE_ROOT/../MolePrivilegeClient"
        [[ -x "$GUI_MAINTENANCE_CLIENT" ]] || return 77
        # Keep all task selection and user data work in the existing user
        # process. Only exact, fixed OS utility requests reach the daemon.
        sudo() {
            while [[ "${1:-}" == -n ]]; do shift; done
            case "${1:-}" in
                true|-v|-k) [[ $# -eq 1 ]] && return 0; return 77 ;;
            esac
            "$GUI_MAINTENANCE_CLIENT" "$@"
        }
        export -f sudo
        MOLE_SUDO_ESTABLISHED=true
        return 0
    fi
    if [[ "${LIUBAI_AUTH_SESSION:-0}" == 1 ]]; then
        /usr/bin/sudo -n -v >/dev/null 2>&1 || return 77
        MOLE_SUDO_ESTABLISHED=true
        return 0
    fi
    local credential=""
    IFS= read -r credential || return 77
    [[ -n "$credential" ]] || return 77
    local rc=0
    ensure_sudo_session_with_password "$credential" "Mole maintenance" || rc=$?
    unset credential
    [[ $rc -eq 0 ]] || { printf 'Administrator authentication failed or was cancelled.\n' >&2; return 77; }
}

gui_without_auth() {
    printf 'Administrator access was not authorized for this operation.\n' >&2
    return 1
}

gui_configure_auth() {
    if [[ "${LIUBAI_ADMIN:-0}" == 1 ]]; then
        gui_authorize || exit $?
    else
        # Do not silently adopt a terminal's cached sudo session.
        adopt_sudo_session() { return 1; }
        ensure_sudo_session() { gui_without_auth; }
        has_sudo_session() { return 1; }
    fi
}

gui_finish_maintenance() {
    local status="${1:-0}" action applied
    stop_sudo_session
    while IFS= read -r action; do
        [[ -z "$action" ]] || log_operation optimize TASK_FAILED "$action" 'task outcome'
    done < <(optimize_failed_actions)
    applied=$(optimize_outcome_count "$MOLE_OPTIMIZE_OUTCOME_APPLIED")
    log_operation_session_end optimize "$applied" 0
    cleanup_temp_files
    return "$status"
}
