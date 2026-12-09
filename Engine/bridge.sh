#!/bin/bash
# Native adapter for the pinned, unmodified GPL Mole source tree.
# Arguments are a fixed action and separate, literal values; never eval input.
set +x
set -euo pipefail
GUI_ENGINE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUI_ACTION="${1:-}"
shift || true
export TERM=dumb
export NO_COLOR=1
export MO_NO_OPLOG="${MO_NO_OPLOG:-0}"
export MO_DEBUG="${LIUBAI_DEBUG:-0}"
# Wake timeout supervisors as soon as their child exits. Keep the original
# deadline, signal forwarding, process-group cleanup and owner-death checks.
export MOLE_GUI_FAST_TIMEOUT=1
export MOLE_GUI_READONLY_PREVIEW=0
export MOLE_GUI_OWNED_JOBS=1
export MOLE_GUI_APP_METADATA_REFRESH=0
export MOLE_GUI_TIMEOUT_LAUNCHER="$GUI_ENGINE_ROOT/process-group"
source "$GUI_ENGINE_ROOT/gui-common.sh"

case "$GUI_ACTION" in
    analyze-read)
        [[ "${LIUBAI_AUTH_SESSION:-0}" == 1 && "${LIUBAI_ADMIN:-0}" == 1 ]] || exit 77
        [[ "${MOLE_TEST_MODE:-0}" != 1 && "${MOLE_TEST_NO_AUTH:-0}" != 1 ]] || exit 77
        [[ $# -ge 1 && $# -le 2 && ( "$1" == fresh || "$1" == cached ) ]] || exit 64
        if [[ $# -eq 2 ]]; then [[ "$2" == /* ]] || exit 64; fi
        # Only the fixed read-only analyzer entry point runs as root. Preserve
        # the invoking user's home for the overview; no root deletion mode is
        # accepted by this transport.
        exec /usr/bin/sudo -n -- /usr/bin/env HOME="$HOME" USER="${USER:-}" LOGNAME="${LOGNAME:-}" \
            PATH=/usr/bin:/bin:/usr/sbin:/sbin "$GUI_ENGINE_ROOT/bin/analyze-go" --gui-analyze "$@"
        ;;
    clean-preview|clean-run)
        GUI_WORK_DIR="${1:?Missing private work directory}"
        [[ -d "$GUI_WORK_DIR" && ! -L "$GUI_WORK_DIR" && -O "$GUI_WORK_DIR" ]] || exit 64
        if [[ "$GUI_ACTION" == clean-run ]]; then
            [[ "${2:-}" == --confirmed ]] || exit 64
            [[ -n "${3:-}" ]] || { printf 'A fixed file selection is required.\n' >&2; exit 64; }
        fi
        # The upstream scan always remains read-only. The selection adapter is
        # the only mutation route, at the original guarded file candidate sink.
        export MOLE_DRY_RUN=1
        source "$GUI_ENGINE_ROOT/bin/clean.sh"
        source "$GUI_ENGINE_ROOT/gui-clean.sh"
        # UI owns the plan file; no dependency on a separately installed CLI's preview.
        CLEAN_PREVIEW_FINAL_FILE="$GUI_WORK_DIR/clean-preview.txt"
        EXPORT_LIST_FILE="$CLEAN_PREVIEW_FINAL_FILE"
        : > "$EXPORT_LIST_FILE"
        : > "$GUI_WORK_DIR/clean-identities.bin"
        gui_configure_auth
        # Emptying Trash can never be represented by a recoverable file plan.
        clean_trash() { return 0; }
        local_args=()
        [[ "${LIUBAI_DEBUG:-0}" != 1 ]] || local_args+=(--debug)
        if [[ -n "${LIUBAI_EXTERNAL:-}" ]]; then local_args+=(--external "$LIUBAI_EXTERNAL"); fi
        if [[ "$GUI_ACTION" == clean-preview ]]; then
            main "${local_args[@]+"${local_args[@]}"}"
        else
            gui_run_selected_cleanup "$3" "${local_args[@]+"${local_args[@]}"}"
        fi
        ;;
    apps)
        export MOLE_GUI_APP_METADATA_REFRESH=1
        source "$GUI_ENGINE_ROOT/bin/uninstall.sh"
        source "$GUI_ENGINE_ROOT/gui-apps.sh"
        trap 'cleanup_temp_files' EXIT
        gui_configure_auth
        uninstall_list_apps
        if [[ -n "${1:-}" ]]; then
            gui_work_dir "$1"
            : > "$1/app-metadata.bin"
            for GUI_ROW in "${apps_data[@]+"${apps_data[@]}"}"; do
                IFS='|' read -r GUI_EPOCH GUI_PATH _ _ _ GUI_USED GUI_KB <<< "$GUI_ROW"
                printf '%s\0%s\0%s\0%s\0' "$GUI_PATH" "$GUI_EPOCH" "$GUI_USED" "$GUI_KB" >> "$1/app-metadata.bin"
            done
        fi
        ;;
    uninstall-preview|uninstall-run|uninstall-batch-preview|uninstall-batch-run)
        GUI_APP_PATH="${1:?Missing application selection}"
        GUI_APP_PATHS=()
        if [[ "$GUI_ACTION" == uninstall-batch-* ]]; then
            gui_read_selection "$1"
            GUI_APP_PATHS=("${GUI_SELECTED_PATHS[@]}")
        else
            GUI_APP_PATHS=("$GUI_APP_PATH")
        fi
        for GUI_APP_PATH in "${GUI_APP_PATHS[@]}"; do
            [[ "$GUI_APP_PATH" == /* && "$GUI_APP_PATH" == *.app && -d "$GUI_APP_PATH" && ! -L "$GUI_APP_PATH" ]] || exit 64
        done
        if [[ "$GUI_ACTION" == *-preview ]]; then
            export MOLE_DRY_RUN=1
            export MOLE_GUI_READONLY_PREVIEW=1
        else
            [[ "${2:-}" == --confirmed ]] || exit 64
            export MOLE_DRY_RUN=0
        fi
        export MOLE_DELETE_MODE="${LIUBAI_UNINSTALL_MODE:-trash}"
        [[ "$MOLE_DELETE_MODE" == trash || "$MOLE_DELETE_MODE" == permanent ]] || exit 64
        source "$GUI_ENGINE_ROOT/bin/uninstall.sh"
        source "$GUI_ENGINE_ROOT/gui-apps.sh"
        trap 'GUI_EXIT=$?; stop_sudo_session; cleanup_temp_files; cleanup "$GUI_EXIT"' EXIT
        export MOLE_CURRENT_COMMAND=uninstall
        log_operation_session_start uninstall
        gui_configure_auth
        GUI_APPS_FILE=$(scan_applications) || exit 1
        load_applications "$GUI_APPS_FILE" || exit 1
        selected_apps=()
        for GUI_APP_ROW in "${apps_data[@]}"; do
            IFS='|' read -r _ GUI_CANDIDATE _ <<< "$GUI_APP_ROW"
            for GUI_APP_PATH in "${GUI_APP_PATHS[@]}"; do
                if [[ "$GUI_CANDIDATE" == "$GUI_APP_PATH" ]]; then
                    if [[ "$GUI_ACTION" == uninstall-batch-* ]]; then
                        gui_selected_index "$GUI_APP_PATH" > /dev/null || exit 65
                    fi
                    selected_apps+=("$GUI_APP_ROW")
                fi
            done
        done
        [[ ${#selected_apps[@]} -eq ${#GUI_APP_PATHS[@]} ]] || { printf 'The selected application changed. Scan again.\n' >&2; exit 65; }
        # The batch routine preserves its complete preview, sibling guard and
        # final identity checks. Its Enter confirmation receives EOF only after
        # the GUI's explicit confirmation (or in read-only preview mode).
        batch_uninstall_applications < /dev/null
        ;;
    maintenance-preview|maintenance-run)
        GUI_TASK="${1:-}"
        source "$GUI_ENGINE_ROOT/lib/optimize/catalog.sh"
        [[ "$GUI_TASK" == all ]] || optimize_catalog_index_for "$GUI_TASK" > /dev/null || exit 64
        if [[ "$GUI_ACTION" == maintenance-preview ]]; then
            export MOLE_DRY_RUN=1
        else
            [[ "${2:-}" == --confirmed ]] || exit 64
            export MOLE_DRY_RUN=0
        fi
        export MOLE_OPTIMIZE_SUDO_AVAILABLE=false
        export MOLE_ENABLE_DISK_VERIFY=1
        export MOLE_CURRENT_COMMAND=optimize
        # optimize.sh invokes main unconditionally; source its libraries directly
        # so a GUI task can never dispatch the CLI's complete maintenance suite.
        source "$GUI_ENGINE_ROOT/lib/core/common.sh"
        source "$GUI_ENGINE_ROOT/lib/optimize/diagnostics.sh"
        source "$GUI_ENGINE_ROOT/lib/optimize/maintenance.sh"
        source "$GUI_ENGINE_ROOT/lib/optimize/tasks.sh"
        source "$GUI_ENGINE_ROOT/lib/manage/whitelist.sh"
        trap 'GUI_EXIT=$?; gui_finish_maintenance "$GUI_EXIT"' EXIT
        log_operation_session_start optimize
        gui_configure_auth
        if [[ "${LIUBAI_ADMIN:-0}" == 1 ]]; then export MOLE_OPTIMIZE_SUDO_AVAILABLE=true; fi
        load_whitelist optimize
        if [[ "$GUI_TASK" == all ]]; then
            for GUI_TASK in "${MOLE_OPTIMIZE_ACTIONS[@]}"; do execute_optimization "$GUI_TASK"; done
        else
            execute_optimization "$GUI_TASK"
        fi
        for ((GUI_I=0; GUI_I<${#MOLE_OPTIMIZE_RESULT_ACTIONS[@]}; GUI_I++)); do
            printf '\nOutcome: %s — %s\n' "${MOLE_OPTIMIZE_RESULT_ACTIONS[GUI_I]}" "${MOLE_OPTIMIZE_RESULT_OUTCOMES[GUI_I]}"
        done
        optimize_outcomes_succeeded
        ;;
    maintenance-list)
        source "$GUI_ENGINE_ROOT/lib/optimize/catalog.sh"
        for ((GUI_I=0; GUI_I<${#MOLE_OPTIMIZE_ACTIONS[@]}; GUI_I++)); do
            printf '%s\0%s\0%s\0' "${MOLE_OPTIMIZE_ACTIONS[GUI_I]}" "${MOLE_OPTIMIZE_HEALTH_NAMES[GUI_I]}" "${MOLE_OPTIMIZE_DESCRIPTIONS[GUI_I]}"
        done
        ;;
    maintenance-diagnostics)
        export MOLE_DRY_RUN=1
        source "$GUI_ENGINE_ROOT/lib/core/common.sh"
        source "$GUI_ENGINE_ROOT/lib/optimize/diagnostics.sh"
        source "$GUI_ENGINE_ROOT/lib/manage/whitelist.sh"
        trap cleanup_temp_files EXIT
        gui_configure_auth
        load_whitelist optimize
        if [[ -n "${1:-}" ]]; then
            gui_work_dir "$1"
            GUI_DETACH_FILE="$1/mounted-images.bin"
            : > "$GUI_DETACH_FILE"
            source "$GUI_ENGINE_ROOT/gui-diagnostics.sh"
            # Replace only the interactive offer, retaining the original CPU
            # diagnosis and candidate eligibility rules.
            opt_diag_offer_detach_candidates() { gui_offer_detach "${1:-}"; }
        fi
        run_optimize_diagnostics
        ;;
    maintenance-detach)
        gui_require_confirmation "${2:-}"
        source "$GUI_ENGINE_ROOT/lib/core/common.sh"
        source "$GUI_ENGINE_ROOT/lib/optimize/diagnostics.sh"
        source "$GUI_ENGINE_ROOT/lib/manage/whitelist.sh"
        source "$GUI_ENGINE_ROOT/gui-diagnostics.sh"
        trap cleanup_temp_files EXIT
        gui_configure_auth
        load_whitelist optimize
        gui_detach_images "$1"
        ;;
    selection-identities)
        [[ $# -gt 0 ]] || exit 64
        for GUI_PATH in "$@"; do
            [[ "$GUI_PATH" == /* ]] || exit 64
            GUI_IDENTITY=$(gui_fingerprint "$GUI_PATH") || exit 65
            printf '%s\0%s\0' "$GUI_PATH" "$GUI_IDENTITY"
        done
        ;;
    installer-scan|installer-run)
        export MOLE_CURRENT_COMMAND=installer
        if [[ "$GUI_ACTION" == installer-run ]]; then gui_require_confirmation "${2:-}"; fi
        # Load at file scope: the upstream cleanup trap needs its declared arrays
        # to remain alive after the adapter function returns. Test mode only
        # suppresses the upstream entrypoint during this source operation.
        MOLE_TEST_MODE=1 source "$GUI_ENGINE_ROOT/bin/installer.sh"
        source "$GUI_ENGINE_ROOT/gui-candidates.sh"
        gui_configure_auth
        gui_installer "$@"
        ;;
    purge-scan|purge-run)
        if [[ "$GUI_ACTION" == purge-run ]]; then gui_require_confirmation "${2:-}"; fi
        MOLE_SKIP_MAIN=1 source "$GUI_ENGINE_ROOT/bin/purge.sh"
        source "$GUI_ENGINE_ROOT/gui-candidates.sh"
        gui_configure_auth
        gui_purge "$@"
        ;;
    config-read|config-write)
        case "${1:-}" in
            clean|optimize) source "$GUI_ENGINE_ROOT/lib/manage/whitelist.sh" ;;
            purge) source "$GUI_ENGINE_ROOT/lib/clean/project.sh" ;;
            *) exit 64 ;;
        esac
        trap cleanup_temp_files EXIT
        source "$GUI_ENGINE_ROOT/gui-settings.sh"
        gui_settings "$@"
        ;;
    history)
        GUI_LIMIT="${1:-100}"
        [[ "$GUI_LIMIT" =~ ^[0-9]+$ && "$GUI_LIMIT" -ge 1 && "$GUI_LIMIT" -le 200 ]] || exit 64
        exec /bin/bash "$GUI_ENGINE_ROOT/bin/history.sh" --json --limit "$GUI_LIMIT"
        ;;
    touchid-status)
        exec /bin/bash "$GUI_ENGINE_ROOT/bin/touchid.sh" status
        ;;
    touchid-preview)
        [[ "${1:-}" == enable || "${1:-}" == disable ]] || exit 64
        exec /bin/bash "$GUI_ENGINE_ROOT/bin/touchid.sh" "$1" --dry-run
        ;;
    touchid-run)
        [[ "${1:-}" == enable || "${1:-}" == disable ]] || exit 64
        gui_require_confirmation "${2:-}"
        # touchid.sh always runs main when sourced. Load it with the read-only
        # status argument, then call its existing enable/disable operation.
        GUI_TOUCHID_COMMAND="$1"
        source "$GUI_ENGINE_ROOT/bin/touchid.sh" status
        trap 'stop_sudo_session; cleanup_temp_files' EXIT
        gui_configure_auth
        [[ "${LIUBAI_ADMIN:-0}" == 1 ]] || exit 77
        main "$GUI_TOUCHID_COMMAND"
        ;;
    cli-help|cli-version)
        [[ "$GUI_ACTION" == cli-help ]] && exec /bin/bash "$GUI_ENGINE_ROOT/mole" --help
        exec /bin/bash "$GUI_ENGINE_ROOT/mole" --version
        ;;
    *) printf 'Unsupported GUI action\n' >&2; exit 64 ;;
esac
