#!/bin/bash
# Replace only the CLI selection UI. Discovery and deletion call original Mole.
set -euo pipefail

gui_emit_candidate() {
    local identity
    identity=$(gui_fingerprint "$1") || return 0
    # Seven NUL-terminated fields; filenames are not interpreted as shell text.
    printf '%s\0%s\0%s\0%s\0%s\0%s\0%s\0' \
        "$1" "$2" "$3" "$4" "$identity" "$5" "$6" >> "$GUI_CANDIDATES_FILE"
}

gui_installer() {
    if [[ "$GUI_ACTION" == installer-scan ]]; then
        gui_work_dir "$1"
        GUI_CANDIDATES_FILE="$1/candidates.bin"
        : > "$GUI_CANDIDATES_FILE"
        collect_installers || return 0
        local i
        for ((i=0; i<${#INSTALLER_PATHS[@]}; i++)); do
            gui_emit_candidate "${INSTALLER_PATHS[i]}" "${INSTALLER_SIZES[i]}" "${INSTALLER_SOURCES[i]}" installer false true
        done
    else
        gui_read_selection "$1"
        gui_require_confirmation "${2:-}"
        collect_installers || { printf 'The installer inventory changed. Scan again.\n' >&2; return 65; }
        local -a indices=()
        local i ignored rc
        for ((i=0; i<${#INSTALLER_PATHS[@]}; i++)); do
            rc=0
            ignored=$(gui_selected_index "${INSTALLER_PATHS[i]}") || rc=$?
            [[ $rc -ne 2 ]] || { printf 'An installer changed after preview.\n' >&2; return 65; }
            [[ $rc -ne 0 ]] || indices+=("$i")
        done
        [[ ${#indices[@]} -eq ${#GUI_SELECTED_PATHS[@]} ]] || { printf 'Some selected installers are no longer eligible.\n' >&2; return 65; }
        export MOLE_DRY_RUN=0
        reset_installer_delete_results
        build_installer_delete_plan "${indices[@]}" || return 65
        rc=0
        execute_installer_delete_plan || rc=$?
        show_summary
        return "$rc"
    fi
}

gui_purge() {
    GUI_SELECTION_VALIDATED=0
    if [[ "$GUI_ACTION" == purge-scan ]]; then
        gui_work_dir "$1"
        GUI_CANDIDATES_FILE="$1/candidates.bin"
        : > "$GUI_CANDIDATES_FILE"
        export MOLE_DRY_RUN=1
        export MOLE_PURGE_INCLUDE_EMPTY="${2:-0}"
    else
        gui_read_selection "$1"
        gui_require_confirmation "${2:-}"
        export MOLE_DRY_RUN=0
        export MOLE_PURGE_YES=1
        export MOLE_PURGE_INCLUDE_EMPTY=1
    fi
    # Dynamic scope exposes the original prepared rows and their guard evidence.
    # stdin is a private PTY so Mole takes its interactive selection branch.
    select_purge_categories() {
        local i ignored rc
        if [[ "$GUI_ACTION" == purge-scan ]]; then
            for ((i=0; i<${#item_paths[@]}; i++)); do
                gui_emit_candidate "${item_paths[i]}" "$((item_sizes[i]*1024))" \
                    "${item_project_paths[i]}" "${item_activity_states[i]}" \
                    "${item_cloud_flags[i]}" "$([[ ${item_size_unknown_flags[i]} == true ]] && echo false || echo true)"
            done
            return 1 # Stop before confirmation and deletion, including in preview.
        fi
        PURGE_SELECTION_RESULT=""
        local matched=0
        for ((i=0; i<${#item_paths[@]}; i++)); do
            rc=0
            ignored=$(gui_selected_index "${item_paths[i]}") || rc=$?
            [[ $rc -ne 2 ]] || { printf 'A project artifact changed after preview.\n' >&2; return 1; }
            if [[ $rc -eq 0 ]]; then
                [[ -z "$PURGE_SELECTION_RESULT" ]] || PURGE_SELECTION_RESULT+=","
                PURGE_SELECTION_RESULT+="$i"
                matched=$((matched+1))
            fi
        done
        [[ $matched -eq ${#GUI_SELECTED_PATHS[@]} ]] || {
            printf 'Some selected artifacts are no longer eligible. Scan again.\n' >&2; return 1;
        }
        GUI_SELECTION_VALIDATED=1
    }
    confirm_purge_cleanup() { [[ "${GUI_SELECTION_VALIDATED:-0}" == 1 && "$GUI_ACTION" == purge-run ]]; }
    [[ -t 0 ]] || { printf 'Purge selection transport is unavailable.\n' >&2; return 69; }
    start_purge
    local rc=0
    perform_purge || rc=$?
    if [[ "$GUI_ACTION" == purge-run && "${GUI_SELECTION_VALIDATED:-0}" != 1 ]]; then return 65; fi
    return "$rc"
}
